import ServiceManagement
import SwiftUI

/// App-wide preferences (⌘,). Settings that act on one stick stay on that stick's pages.
struct SettingsView: View {
    @Bindable var store: StickStore
    @AppStorage("mysticks.menuOnly") private var menuOnly = false
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var notifyFeedback: String?
    @State private var notifyDenied = false
    @State private var sendingTestNotify = false
    @State private var clashTestFeedback: String?
    @State private var clashTestOK = false
    @State private var testingClash = false

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label(L("通用", "General"), systemImage: "gearshape") }

            alertsTab
                .tabItem { Label(L("告警", "Alerts"), systemImage: "bell.badge") }

            agentTab
                .tabItem { Label(L("设备服务", "Agent"), systemImage: "cpu") }

            if store.clashEnv.detected || store.clashTUNSyncEnabled {
                proxyTab
                    .tabItem { Label(L("代理兼容", "Proxy"), systemImage: "network.badge.shield.half.filled") }
            }
        }
        .frame(width: 480, height: 390)
        .onAppear {
            store.clashEnv = ClashTUNCoordinator.detectEnvironment()
        }
    }

    private var generalTab: some View {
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
                Toggle(L("演示模式", "Demo Mode"), isOn: Binding(get: { store.demoModeEnabled }, set: { _ in store.toggleDemoMode() }))
            } footer: {
                Text(L("使用模拟数据浏览界面，不会修改任何设备。快捷键 ⇧⌘D。",
                       "Preview the interface with simulated data without touching any device. Shortcut: ⇧⌘D."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var alertsTab: some View {
        Form {
            Section {
                Toggle(L("智能告警通知", "Smart Alerts"), isOn: $store.smartAlertsEnabled)
                HStack {
                    Text(L("验证通知权限", "Verify notifications"))
                    Spacer()
                    Button(L("发送测试通知", "Send Test Notification")) {
                        sendingTestNotify = true
                        notifyFeedback = nil
                        notifyDenied = false
                        Task { @MainActor in
                            let res = await SMSNotifier.shared.sendTestNotification(
                                title: L("MySticks 通知测试", "MySticks Notification Test"),
                                body: L("智能告警通道工作正常（可在 macOS「系统设置 → 通知 → MySticks」调整横幅样式）。",
                                        "Smart alerts are working. Customize banner style in System Settings → Notifications → MySticks.")
                            )
                            sendingTestNotify = false
                            switch res {
                            case .sent:
                                notifyFeedback = L("已发送测试通知（如未弹出，请检查「勿扰模式」或系统通知样式）。",
                                                   "Test notification sent. If no banner appeared, check Focus / Do Not Disturb or notification style.")
                                store.showToast(L("已发送测试通知", "Test notification sent"))
                            case .denied:
                                notifyDenied = true
                                notifyFeedback = L("macOS 已关闭 MySticks 通知权限，请在系统设置中开启。",
                                                   "Notifications are disabled for MySticks in macOS System Settings.")
                            case .unavailable:
                                notifyFeedback = L("请从 /Applications/MySticks.app 启动以启用系统通知。",
                                                   "Launch from /Applications/MySticks.app to enable notifications.")
                            case .failed(let msg):
                                notifyFeedback = L("发送失败：\(msg)", "Failed: \(msg)")
                            }
                        }
                    }
                    .controlSize(.small)
                    .disabled(sendingTestNotify)
                }
                if let notifyFeedback {
                    HStack(spacing: 8) {
                        Text(notifyFeedback)
                            .font(.caption)
                            .foregroundStyle(notifyDenied ? .orange : .secondary)
                        Spacer()
                        if notifyDenied || notifyFeedback.contains("勿扰") || notifyFeedback.contains("Focus") {
                            Button(L("打开系统通知设置", "Open Notification Settings")) {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
            } header: {
                Text(L("告警与提醒", "Alerts & Notifications"))
            } footer: {
                Text(L("在持续高温（≥78°C）、月流量达 75/90/100%、3 分钟突增 ≥150 MB、Mac 有 Wi-Fi 时忘关全量 4G、进入数据漫游、持续极弱信号或回家隧道失联时发送 macOS 通知，均内置持续观察窗与冷却防抖。",
                       "Sends debounced macOS alerts with sustain windows and cooldowns for sustained high temp (≥78°C), quota milestones (75/90/100%), rapid drain (≥150 MB/3m), forgotten Full 4G on Wi-Fi, roaming, extreme weak signal, or home tunnel outage."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var agentTab: some View {
        Form {
            Section {
                Toggle(L("接入时自动安装或更新 stickd", "Auto-install or update stickd on plug-in"), isOn: $store.autoSyncAgentOnPlug)
            } header: {
                Text(L("设备服务", "Device Agent"))
            } footer: {
                Text(L("更新前校验应用包，完成后核对设备上的文件与运行版本。可在「设备 → 设备服务」中手动安装或核验。",
                       "Verifies the embedded bundle before upload and validates disk and live hashes afterward. Manual controls live in Device → Agent Service."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var proxyTab: some View {
        Form {
            Section {
                HStack(spacing: 8) {
                    Circle()
                        .fill(store.clashEnv.running ? Color.green : Color.secondary)
                        .frame(width: 8, height: 8)
                    Text(store.clashEnv.running
                         ? L("已检测到 \(store.clashEnv.appName) 正在运行", "\(store.clashEnv.appName) is running")
                         : L("已检测到本机安装 \(store.clashEnv.appName)", "\(store.clashEnv.appName) detected on this Mac"))
                        .font(.subheadline)
                    Spacer()
                    Button(L("重新检测", "Re-check")) {
                        store.clashEnv = ClashTUNCoordinator.detectEnvironment()
                    }
                    .controlSize(.small)
                }
                Toggle(L("切回分流时自动刷新 Clash TUN", "Auto-refresh Clash TUN on Full 4G → Split"), isOn: $store.clashTUNSyncEnabled)
                if store.clashTUNSyncEnabled {
                    Toggle(L("切网后自动清理公网僵尸连接（保留回家内网）", "Auto-flush stale public connections on route switch"), isOn: $store.clashAutoFlushConnections)
                    TextField(L("外部控制器地址", "Controller URL"), text: $store.clashControllerURL, prompt: Text("http://127.0.0.1:9097"))
                        .textFieldStyle(.roundedBorder)
                    SecureField(L("控制器 Secret（仅存本机 0600 私有文件）", "Controller Secret (local 0600 file only)"), text: $store.clashControllerSecret)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button(testingClash ? L("测试中…", "Testing…") : L("测试连接", "Test Connection")) {
                            testingClash = true
                            clashTestFeedback = nil
                            let url = store.clashControllerURL
                            let secret = store.clashControllerSecret
                            Task { @MainActor in
                                let res = await ClashTUNCoordinator.fetchTUNConfig(baseURL: url, secret: secret)
                                testingClash = false
                                switch res {
                                case .success(let info):
                                    clashTestOK = true
                                    let tunState = info.tunEnabled
                                        ? L("TUN 已开启（\(info.stack.isEmpty ? "default" : info.stack)）", "TUN enabled (\(info.stack.isEmpty ? "default" : info.stack))")
                                        : L("TUN 当前未开启", "TUN currently off")
                                    clashTestFeedback = L("已连通 · \(tunState)", "Connected · \(tunState)")
                                case .failure(let err):
                                    clashTestOK = false
                                    clashTestFeedback = err.localizedDescription
                                }
                            }
                        }
                        .controlSize(.small)
                        .disabled(testingClash)
                        Spacer()
                    }
                    if let clashTestFeedback {
                        Text(clashTestFeedback)
                            .font(.caption)
                            .foregroundStyle(clashTestOK ? .green : .orange)
                    }
                }
            } header: {
                Text(L("代理兼容（自动感知）", "Proxy Compatibility (Auto-Detected)"))
            } footer: {
                Text(L("仅在检测到本机 Clash / Mihomo 时显现。开启后，从「4G 全部流量」切回「仅内网分流」时会通过本机回环官方 API 短暂关闭并恢复 TUN，绕过 mihomo macOS 网卡监听缺陷（#3510），实现全自动无感切换。",
                       "Shown only when Clash / Mihomo is detected on this Mac. When enabled, Full 4G → Split briefly toggles TUN via the local loopback External Controller API to avoid mihomo macOS issue #3510."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
