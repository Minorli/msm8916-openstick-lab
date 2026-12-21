import ServiceManagement
import SwiftUI

/// App-wide preferences (⌘,). Settings that act on one stick stay on that stick's pages.
struct SettingsView: View {
    @Bindable var store: StickStore
    @AppStorage("mysticks.menuOnly") private var menuOnly = false
    @State private var login = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section(L("通用", "General")) {
                Picker(L("界面语言", "Language"), selection: $store.appLanguage) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                Toggle(L("仅在菜单栏常驻，隐藏 Dock 图标", "Menu bar only (hide Dock icon)"), isOn: $menuOnly)
                    .onChange(of: menuOnly) { _, enabled in NSApp.setActivationPolicy(enabled ? .accessory : .regular) }
                Toggle(L("登录 Mac 时启动 MySticks", "Launch MySticks at login"), isOn: $login)
                    .onChange(of: login) { _, enabled in
                        guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            login = SMAppService.mainApp.status == .enabled
                            store.showToast(L("请在系统设置中检查登录项权限", "Check Login Items permission in System Settings"))
                        }
                    }
                Toggle(L("在菜单栏显示网速", "Show live speed in menu bar"), isOn: $store.showSpeedInMenuBar)
            }
            Section {
                Toggle(L("智能告警通知", "Smart Alerts"), isOn: $store.smartAlertsEnabled)
                HStack {
                    Text(L("验证通知权限", "Verify notifications"))
                    Spacer()
                    Button(L("发送测试通知", "Send Test Notification")) {
                        SMSNotifier.shared.postSmartAlert(
                            id: "mysticks.test.\(Int(Date().timeIntervalSince1970))",
                            title: L("MySticks 通知测试", "MySticks Notification Test"),
                            body: L("智能告警通道工作正常（可在 macOS「系统设置 → 通知 → MySticks」调整横幅样式）。",
                                    "Smart alerts are working. Customize banner style in System Settings → Notifications → MySticks.")
                        )
                        store.showToast(L("已发送测试通知", "Test notification sent"))
                    }
                    .controlSize(.small)
                }
            } header: {
                Text(L("告警与提醒", "Alerts & Notifications"))
            } footer: {
                Text(L("在持续高温（≥78°C）、月流量达 75/90/100%、3 分钟突增 ≥150 MB、Mac 有 Wi-Fi 时忘关全量 4G、进入数据漫游、持续极弱信号或回家隧道失联时发送 macOS 通知，均内置持续观察窗与冷却防抖。",
                       "Sends debounced macOS alerts with sustain windows and cooldowns for sustained high temp (≥78°C), quota milestones (75/90/100%), rapid drain (≥150 MB/3m), forgotten Full 4G on Wi-Fi, roaming, extreme weak signal, or home tunnel outage."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle(L("接入时自动安装或更新 stickd", "Auto-install or update stickd on plug-in"), isOn: $store.autoSyncAgentOnPlug)
            } header: {
                Text(L("设备服务", "Device Agent"))
            } footer: {
                Text(L("更新前校验应用包，完成后核对设备上的文件与运行版本。可在「设备 → 设备服务」中手动安装或核验。",
                       "Verifies the embedded bundle before upload and validates disk and live hashes afterward. Manual controls live in Device → Agent Service."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle(L("演示模式", "Demo Mode"), isOn: Binding(get: { store.demoModeEnabled }, set: { _ in store.toggleDemoMode() }))
            } footer: {
                Text(L("使用模拟数据浏览界面，不会修改任何设备。快捷键 ⇧⌘D。",
                       "Preview the interface with simulated data without touching any device. Shortcut: ⇧⌘D."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
