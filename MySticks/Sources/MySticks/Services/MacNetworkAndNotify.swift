import AppKit
import Foundation
import Network
import UserNotifications

/// Observes Mac's Wi-Fi network availability without touching any macOS system settings.
final class MacWiFiPathWatcher: @unchecked Sendable {
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let queue = DispatchQueue(label: "com.opensticklab.mysticks.wifimonitor")
    private var lastSatisfied: Bool?
    private var lastInterface: String = ""

    func start(onChange: @escaping @Sendable (Bool, String) -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            let iface = path.availableInterfaces.first(where: { $0.type == .wifi })?.name ?? ""
            if self?.lastSatisfied != satisfied || (!iface.isEmpty && self?.lastInterface != iface) {
                self?.lastSatisfied = satisfied
                if !iface.isEmpty { self?.lastInterface = iface }
                onChange(satisfied, iface.isEmpty ? (self?.lastInterface ?? "") : iface)
            }
        }
        monitor.start(queue: queue)
    }

    func stop() {
        monitor.cancel()
    }
}

/// Native macOS notification publisher for incoming SMS with one-click "复制验证码" action.
@MainActor
final class SMSNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SMSNotifier()
    private let copyActionID = "COPY_OTP_ACTION"
    private let categoryID = "SMS_OTP_CATEGORY"
    private var configured = false

    private var isAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func setupIfPossible() {
        guard isAppBundle, !configured else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let copyAction = UNNotificationAction(identifier: copyActionID, title: L("复制验证码", "Copy Code"), options: [.authenticationRequired])
        let category = UNNotificationCategory(identifier: categoryID, actions: [copyAction], intentIdentifiers: [])
        center.setNotificationCategories([category])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func postIncomingSMS(sender: String, body: String, otp: String?) {
        guard isAppBundle else { return }
        setupIfPossible()
        let content = UNMutableNotificationContent()
        content.title = otp == nil ? L("新短信", "New SMS") : L("收到验证码", "Verification Code Received")
        content.body = L("打开 MySticks 查看详情", "Open MySticks to view details")
        content.sound = .default
        if let otp {
            content.categoryIdentifier = categoryID
            content.userInfo = ["otp": otp]
        }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func postIncomingCall(number: String, stickLabel: String) {
        guard isAppBundle else { return }
        setupIfPossible()
        let content = UNMutableNotificationContent()
        content.title = L("来电提醒 · \(stickLabel)", "Incoming Call · \(stickLabel)")
        content.body = L("请在 MySticks「通话」页查看来电。", "Open MySticks → Comms to manage this call.")
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func postHighTemperatureWarning(stickLabel: String, tempC: Double) {
        postSmartAlert(
            id: "mysticks.thermal.\(stickLabel)",
            title: L("设备温度偏高 · \(stickLabel)", "High Temperature · \(stickLabel)"),
            body: L(
                String(format: "当前机身温度 %.1f°C，请移至通风处，避免置于密闭包内或暴晒。", tempC),
                String(format: "Stick temperature reached %.1f°C. Move to a cooler, ventilated spot.", tempC)
            )
        )
    }

    func postSmartAlert(id: String, title: String, body: String) {
        guard isAppBundle else { return }
        setupIfPossible()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    enum TestNotificationResult: Sendable {
        case sent
        case denied
        case unavailable
        case failed(String)
    }

    func sendTestNotification(title: String, body: String) async -> TestNotificationResult {
        guard isAppBundle else { return .unavailable }
        setupIfPossible()
        let center = UNUserNotificationCenter.current()
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                if !granted { return .denied }
            } catch {
                return .failed(error.localizedDescription)
            }
            settings = await center.notificationSettings()
        }
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return .denied
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: "mysticks.test.\(UUID().uuidString)", content: content, trigger: nil)
        do {
            try await center.add(req)
            return .sent
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == copyActionID, Date().timeIntervalSince(response.notification.date) < 300,
           let otp = response.notification.request.content.userInfo["otp"] as? String {
            Task { @MainActor in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(otp, forType: .string)
            }
        }
        completionHandler()
    }
}
