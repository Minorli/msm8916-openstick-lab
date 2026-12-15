import AppKit
import SwiftUI

@main
struct MySticksApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = StickStore()

    var body: some Scene {
        Window("MySticks", id: "main") {
            MainWindowView(store: store)
                .frame(minWidth: 900, minHeight: 620)
        }
        .windowStyle(.automatic)
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1060, height: 700)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(store.demoModeEnabled ? "退出演示模式" : "进入演示模式") {
                    store.toggleDemoMode()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("模拟收到验证码短信") {
                    store.simulateIncomingOTP(for: store.selectedStickID)
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView(store: store)
        }

        MenuBarExtra {
            MenuBarPopoverView(store: store)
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

private struct MenuBarIconLabel: View {
    let store: StickStore

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: iconName)
                .symbolRenderingMode(.hierarchical)

            if store.showSpeedInMenuBar,
               let stick = store.activeConnectedStick,
               !stick.airplaneMode {
                Text(formatCompactSpeed(stick.currentDownloadMbps))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
            }
        }
    }

    private var iconName: String {
        guard let stick = store.activeConnectedStick else {
            return "cellularbars"
        }
        if stick.airplaneMode {
            return "airplane"
        }
        if stick.hotspot.enabled {
            return "personalhotspot"
        }
        return "cellularbars"
    }

    private func formatCompactSpeed(_ mbps: Double) -> String {
        if mbps >= 10 {
            return String(format: "%.0fM", mbps)
        }
        return String(format: "%.1fM", mbps)
    }
}
