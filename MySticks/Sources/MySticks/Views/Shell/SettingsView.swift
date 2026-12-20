import ServiceManagement
import SwiftUI

/// App-wide preferences (⌘,). Settings that act on one stick stay on that stick's pages.
struct SettingsView: View {
    @Bindable var store: StickStore
    @AppStorage("mysticks.menuOnly") private var menuOnly = false
    @State private var login = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("通用") {
                Toggle("仅在菜单栏常驻，隐藏 Dock 图标", isOn: $menuOnly)
                    .onChange(of: menuOnly) { _, enabled in NSApp.setActivationPolicy(enabled ? .accessory : .regular) }
                Toggle("登录 Mac 时启动 MySticks", isOn: $login)
                    .onChange(of: login) { _, enabled in
                        guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            login = SMAppService.mainApp.status == .enabled
                            store.showToast("请在系统设置中检查登录项权限")
                        }
                    }
                Toggle("在菜单栏显示网速", isOn: $store.showSpeedInMenuBar)
            }
            Section {
                Toggle("智能告警通知", isOn: $store.smartAlertsEnabled)
                HStack {
                    Text("验证通知权限")
                    Spacer()
                    Button("发送测试通知") {
                        SMSNotifier.shared.postSmartAlert(
                            id: "mysticks.test.\(Int(Date().timeIntervalSince1970))",
                            title: "MySticks 通知测试",
                            body: "智能告警通道工作正常（可在 macOS「系统设置 → 通知 → MySticks」调整横幅样式）。"
                        )
                        store.showToast("已发送测试通知")
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("告警与提醒")
            } footer: {
                Text("在持续高温（≥78°C）、月流量达 75/90/100%、3 分钟突增 ≥150 MB、Mac 有 Wi-Fi 时忘关全量 4G、进入数据漫游、持续极弱信号或回家隧道失联时发送 macOS 通知，均内置持续观察窗与冷却防抖。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("接入时自动安装或更新 stickd", isOn: $store.autoSyncAgentOnPlug)
            } header: {
                Text("设备服务")
            } footer: {
                Text("更新前校验应用包，完成后核对设备上的文件与运行版本。可在「设备 → 设备服务」中手动安装或核验。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("演示模式", isOn: Binding(get: { store.demoModeEnabled }, set: { _ in store.toggleDemoMode() }))
            } footer: {
                Text("使用模拟数据浏览界面，不会修改任何设备。快捷键 ⇧⌘D。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}
