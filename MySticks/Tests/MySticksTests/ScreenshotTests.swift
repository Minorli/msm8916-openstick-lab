import AppKit
import Foundation
import SwiftUI
import Testing
@testable import MySticks

@MainActor
@Test func renderReadmeScreenshotsWhenRequested() throws {
    guard let outDir = ProcessInfo.processInfo.environment["MYSTICKS_SCREENSHOT_DIR"], !outDir.isEmpty else {
        return
    }
    let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

    let app = NSApplication.shared
    app.setActivationPolicy(.regular)

    let store = makeShowcaseDemoStore()

    // 1. Main window — 概览 (Light mode, native macOS appearance)
    store.selectedSection = .overview
    try renderWindow(
        MainWindowView(store: store),
        size: NSSize(width: 1100, height: 815),
        title: "概览",
        subtitle: "1917 · 主力",
        appearance: NSAppearance(named: .aqua),
        withChrome: true,
        to: dirURL.appendingPathComponent("screenshot-main.png")
    )

    // 2. Main window — 出行 (Light mode)
    store.selectedSection = .travel
    try renderWindow(
        MainWindowView(store: store),
        size: NSSize(width: 1100, height: 815),
        title: "出行",
        subtitle: "1917 · 主力",
        appearance: NSAppearance(named: .aqua),
        withChrome: true,
        to: dirURL.appendingPathComponent("screenshot-travel.png")
    )

    // 3. Menu bar popover (Dark mode for crisp contrast beside light main window)
    store.selectedSection = .overview
    try renderPopover(
        MenuBarPopoverView(store: store),
        width: 316,
        appearance: NSAppearance(named: .darkAqua),
        to: dirURL.appendingPathComponent("screenshot-menubar.png")
    )
}

@MainActor
private func makeShowcaseDemoStore() -> StickStore {
    let store = StickStore(startServices: false)
    store.demoModeEnabled = true
    store.macWiFiOnline = true

    let now = Date()
    let cal = Calendar.current
    let fmt = DateFormatter()
    fmt.dateFormat = "yyyy-MM-dd"

    // 14-day synthetic daily cellular usage (realistic travel profile)
    let dailyMBs: [Double] = [420, 680, 310, 950, 1240, 540, 380, 810, 1460, 720, 490, 1120, 890, 640]
    let daily: [DailyTrafficPoint] = dailyMBs.enumerated().map { idx, mb in
        let day = cal.date(byAdding: .day, value: idx - (dailyMBs.count - 1), to: now) ?? now
        let rx = UInt64(mb * 0.78 * 1_048_576)
        let tx = UInt64(mb * 0.22 * 1_048_576)
        return DailyTrafficPoint(date: fmt.string(from: day), rxBytes: rx, txBytes: tx)
    }

    // Smooth 36-point synthetic live throughput curve
    let dlSeries: [Double] = [
        18.2, 22.4, 26.8, 31.5, 28.4, 24.1, 29.7, 35.2, 38.6, 33.4, 27.9, 31.2,
        36.8, 41.2, 39.5, 34.0, 29.8, 32.6, 37.4, 42.1, 40.3, 35.8, 31.1, 34.7,
        38.9, 44.2, 41.8, 36.4, 33.2, 37.5, 40.6, 38.2, 34.9, 36.1, 39.4, 37.8
    ]
    let history: [TrafficSample] = dlSeries.enumerated().map { idx, dl in
        let t = now.addingTimeInterval(Double(idx - dlSeries.count) * 2.5)
        let ul = (dl * 0.28 + sin(Double(idx) * 0.6) * 1.4).rounded() / 1.0
        return TrafficSample(timestamp: t, downloadMbps: dl, uploadMbps: max(2.1, ul))
    }

    store.updateStick("1917") { s in
        s.isConnected = true
        s.isLiveHardware = false
        s.transport = .stickdHTTP
        s.adbSerial = "openstick-1917"
        s.boardID = "0x1917demo"
        s.firmwareVersion = "Debian GNU/Linux 12"
        s.kernelVersion = "Linux 6.4.0 arm64"
        s.modemRevision = "UFI103_CT"
        s.uptimeSeconds = 18_420
        s.cpuMHz = 800
        s.memoryUsedMB = 118
        s.memoryTotalMB = 372
        s.diskSummary = "1.1G / 6.7G (17%)"
        s.carrier = "中国联通"
        s.registrationState = "home"
        s.operatorCode = "46001"
        s.apn = "internet"
        s.dataAllowed = true
        s.dataEnabled = true
        s.dataRoaming = false
        s.modemState = "connected"
        s.modemFailedReason = ""
        s.ipAddress = "100.64.18.42"
        s.managementIP = "10.191.17.1"
        s.wifiIP = "10.42.0.1"
        s.usbProtocol = .cdcNCM
        s.activeUSBFunctions = ["ncm.usb0", "ffs.adb"]
        s.workMode = .hybrid
        s.wifiRole = .hotspotAP
        s.hotspot = HotspotConfig(enabled: true, ssid: "MySticks-1917", password: "", channel: 6, connectedClients: [
            ConnectedClient(name: "iPhone", ipAddress: "10.42.0.28", signalRSSI: -48)
        ])
        s.homeSubnets = ["172.16.0.0/24"]
        s.homeRoutingMode = .splitHomeOnly
        s.homeDNSServer = "172.16.0.1"
        s.wgInstalled = true
        s.wgConfigured = true
        s.wgActive = true
        s.wgEgressMode = .homeOnly
        s.wgHandshake = Int64(now.addingTimeInterval(-38).timeIntervalSince1970)
        s.vpnStatusSummary = "WireGuard · 仅内网 (home)"
        s.cellularReachable = true
        s.homeReachable = true
        s.systemTimeDriftSec = 0
        s.powerSource = "usb_host"
        s.todayUsedMB = 640.0
        s.sessionUsedMB = 312.5
        s.monthlyUsedGB = 10.42
        s.monthlyLimitGB = 60.0
        s.dailyTraffic = daily
        s.currentDownloadMbps = 37.8
        s.currentUploadMbps = 11.4
        s.trafficHistory = history
        s.rf = RFMetrics(rsrp: -82, rsrq: -7, sinr: 18.4, band: "LTE B3", cellID: "0x04A21F", pci: 214, networkType: "LTE")
        s.earfcn = 1650
        s.tac = "0x1A04"
        s.supportedBands = ["B1", "B3", "B5", "B8", "B38", "B40"]
        s.paths = PathReport(
            checked: now,
            defaultInterface: "en0",
            internet: "en0",
            domestic: "en0",
            home: "en7",
            usb: "en7",
            target: "172.16.0.1"
        )
        s.agentSyncState = .upToDate(version: "1.3.1", shaPrefix: "8b4e16bf3a")
        s.agentCapabilities = ["preflight.v1", "preflight.v2", "auth.rotate", "auth.token"]
        s.smsArchiveCount = 12
        s.smsThreads = [
            SMSThread(contact: "10690999", displayName: "Homelab 验证", messages: [
                SMSMessage(sender: "10690999", body: "【Homelab】登录验证码 482916，5 分钟内有效。", date: now.addingTimeInterval(-180), isIncoming: true, isRead: false, storageKey: "demo-1")
            ])
        ]
        s.networkEvents = [
            NetworkEvent(at: Int64(now.addingTimeInterval(-2400).timeIntervalSince1970), message: "蜂窝状态 · connected"),
            NetworkEvent(at: Int64(now.addingTimeInterval(-2360).timeIntervalSince1970), message: "回家出口 · home"),
            NetworkEvent(at: Int64(now.addingTimeInterval(-2310).timeIntervalSince1970), message: "已确认网络配置"),
            NetworkEvent(at: Int64(now.addingTimeInterval(-120).timeIntervalSince1970), message: "蜂窝直连与家庭探测通过")
        ]
    }

    store.updateStick("1679") { s in
        s.isConnected = true
        s.isLiveHardware = false
        s.transport = .stickdHTTP
        s.standby = true
        s.carrier = "中国电信"
        s.registrationState = "home"
        s.dataAllowed = true
        s.dataEnabled = true
        s.modemState = "connected"
        s.managementIP = "10.167.9.1"
        s.homeRoutingMode = .splitHomeOnly
        s.rf = RFMetrics(rsrp: -89, rsrq: -9, sinr: 14.2, band: "LTE B1", cellID: "0x02C118", pci: 108, networkType: "LTE")
        s.cellularReachable = true
        s.homeReachable = true
        s.agentSyncState = .upToDate(version: "1.3.1", shaPrefix: "8b4e16bf3a")
    }

    store.speedTestCN = HTTPSpeedTestResult(
        region: "cn", target: "阿里云镜像", latencyMs: 36, downloadMbps: 42.6,
        bytes: 2_097_152, durationMs: 410, egressMode: "home", testedAt: ""
    )
    store.speedTestGlobal = HTTPSpeedTestResult(
        region: "global", target: "Cloudflare", latencyMs: 148, downloadMbps: 24.8,
        bytes: 2_097_152, durationMs: 680, egressMode: "home", testedAt: ""
    )

    store.preflight["1917"] = PreflightReport(
        checkedAt: Int64(now.addingTimeInterval(-25).timeIntervalSince1970),
        ready: true,
        items: [
            .init(id: "trial", title: "网络试用", status: "ok", detail: "没有待确认的变更", offline: true),
            .init(id: "clock", title: "时钟", status: "ok", detail: "已与网络时间同步", offline: true),
            .init(id: "sim", title: "SIM 与注册", status: "ok", detail: "已注册 中国联通", offline: true),
            .init(id: "roaming", title: "漫游", status: "ok", detail: "数据漫游已关闭", offline: false),
            .init(id: "data", title: "蜂窝数据", status: "ok", detail: "蜂窝直连已验证", offline: false),
            .init(id: "hotspot", title: "热点加密", status: "ok", detail: "热点已加密（wpa-psk）", offline: true),
            .init(id: "access", title: "管理保护", status: "ok", detail: "PIN 与 SSH 设置正常", offline: true),
            .init(id: "sms", title: "短信归档", status: "ok", detail: "归档正常，已配置推送", offline: true),
            .init(id: "storage", title: "存储空间", status: "ok", detail: "剩余 5.4 GB", offline: true),
            .init(id: "home", title: "回家隧道", status: "ok", detail: "家庭地址可达", offline: false),
            .init(id: "apn", title: "APN", status: "ok", detail: "APN internet", offline: false),
            .init(id: "traffic", title: "流量统计", status: "ok", detail: "按 qmi 计数", offline: false)
        ]
    )

    store.positions["1917"] = [
        PositionResult(name: "靠窗书桌", cell: "LTE B3 · PCI 214", sinr: [17.8, 18.4, 18.1, 18.6, 18.2], rsrq: [-7, -7, -8, -7, -7], rsrp: [-82, -81, -82, -83, -82]),
        PositionResult(name: "室内茶几", cell: "LTE B3 · PCI 214", sinr: [11.2, 10.6, 12.0, 11.4, 10.9], rsrq: [-11, -12, -10, -11, -12], rsrp: [-94, -95, -93, -94, -95])
    ]

    store.selectedStickID = "1917"
    return store
}

@MainActor
private func renderWindow<V: View>(
    _ view: V,
    size: NSSize,
    title: String,
    subtitle: String,
    appearance: NSAppearance?,
    withChrome: Bool,
    to url: URL
) throws {
    let style: NSWindow.StyleMask = withChrome ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.borderless]
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: false)
    window.appearance = appearance
    window.title = title
    window.subtitle = subtitle
    window.toolbarStyle = .unified
    window.isOpaque = false
    window.backgroundColor = .windowBackgroundColor

    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.appearance = appearance
    window.contentView = host
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)

    RunLoop.main.run(until: Date().addingTimeInterval(0.9))
    window.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))

    try captureWindow(window, to: url)
    window.orderOut(nil)
}

@MainActor
private func renderPopover<V: View>(
    _ view: V,
    width: CGFloat,
    appearance: NSAppearance?,
    to url: URL
) throws {
    let wrapped = view
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.14), lineWidth: 1))
    let host = NSHostingView(rootView: wrapped)
    host.appearance = appearance
    let fitting = host.fittingSize
    let size = NSSize(width: width, height: max(390, fitting.height))

    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = true
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    window.center()
    window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)

    RunLoop.main.run(until: Date().addingTimeInterval(0.6))
    window.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))

    try captureWindow(window, to: url)
    window.orderOut(nil)
}

@MainActor
private func captureWindow(_ window: NSWindow, to url: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-l", String(window.windowNumber), url.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: url.path) else {
        throw NSError(domain: "Screenshot", code: Int(process.terminationStatus))
    }
}
