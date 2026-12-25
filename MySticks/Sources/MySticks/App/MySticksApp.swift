import AppKit
import SwiftUI

@main
struct MySticksApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = StickStore()

    var body: some Scene {
        WindowGroup("MySticks", id: "main") {
            MainWindowView(store: store)
                .id(store.languageRevision)
                .environment(\.locale, store.appLanguage.locale)
                .frame(minWidth: 900, minHeight: 620)
                .background(MainWindowLifecycleBridge(store: store))
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1060, height: 700)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button(store.demoModeEnabled ? L("退出演示模式", "Exit Demo Mode") : L("进入演示模式", "Enter Demo Mode")) {
                    store.toggleDemoMode()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button(L("模拟收到验证码短信", "Simulate Incoming OTP SMS")) {
                    store.simulateIncomingOTP(for: store.selectedStickID)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(store: store)
                .id(store.languageRevision)
                .environment(\.locale, store.appLanguage.locale)
        }

        MenuBarExtra {
            MenuBarPopoverView(store: store)
                .id(store.languageRevision)
                .environment(\.locale, store.appLanguage.locale)
        } label: {
            MenuBarIconLabel(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(UserDefaults.standard.bool(forKey: "mysticks.menuOnly") ? .accessory : .regular)
        if let pngURL = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
           let img = NSImage(contentsOf: pngURL) {
            NSApp.applicationIconImage = img
        } else if let icnsURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
                  let img = NSImage(contentsOf: icnsURL) {
            NSApp.applicationIconImage = img
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar when the main window is closed, just like native macOS utilities.
        false
    }
}

enum MainWindowCoordinator {
    static let windowIdentifier = NSUserInterfaceItemIdentifier("mysticks.main")

    @MainActor
    static func openOrFocus(using openWindow: OpenWindowAction) {
        if let existing = NSApp.windows.first(where: {
            $0.identifier == windowIdentifier && ($0.isVisible || $0.isMiniaturized)
        }) {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct MainWindowLifecycleBridge: NSViewRepresentable {
    let store: StickStore

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store)
    }

    func makeNSView(context: Context) -> LifecycleView {
        let view = LifecycleView()
        view.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return view
    }

    func updateNSView(_ nsView: LifecycleView, context: Context) {
        context.coordinator.attach(to: nsView.window)
    }

    static func dismantleNSView(_ nsView: LifecycleView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class LifecycleView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }

    @MainActor
    final class Coordinator {
        private let store: StickStore
        private weak var trackedWindow: NSWindow?
        private var observers: [NSObjectProtocol] = []

        init(store: StickStore) {
            self.store = store
        }

        private func clearObservers() {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
            observers.removeAll()
        }

        private func syncVisibility(for window: NSWindow?) {
            guard let window else {
                store.setMainWindowVisible(false)
                return
            }
            let active = window.isVisible && !window.isMiniaturized && window.isKeyWindow
            store.setMainWindowVisible(active)
        }

        func attach(to window: NSWindow?) {
            guard window !== trackedWindow else { return }
            clearObservers()
            trackedWindow = window
            if let window {
                window.identifier = MainWindowCoordinator.windowIdentifier
                syncVisibility(for: window)
                let nc = NotificationCenter.default
                observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self, weak window] _ in
                    Task { @MainActor [weak self, weak window] in
                        window?.identifier = nil
                        self?.store.setMainWindowVisible(false)
                    }
                })
                for name in [
                    NSWindow.didBecomeKeyNotification,
                    NSWindow.didResignKeyNotification,
                    NSWindow.didMiniaturizeNotification,
                    NSWindow.didDeminiaturizeNotification
                ] {
                    observers.append(nc.addObserver(forName: name, object: window, queue: .main) { [weak self, weak window] _ in
                        Task { @MainActor [weak self, weak window] in
                            self?.syncVisibility(for: window)
                        }
                    })
                }
            } else {
                store.setMainWindowVisible(false)
            }
        }

        func detach() {
            clearObservers()
            trackedWindow = nil
            store.setMainWindowVisible(false)
        }
    }
}

private struct MenuBarIconLabel: View {
    let store: StickStore

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: store.menuBarIconName)
                .symbolRenderingMode(.hierarchical)

            if let speed = store.menuBarSpeedText {
                Text(speed)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
        }
    }
}
