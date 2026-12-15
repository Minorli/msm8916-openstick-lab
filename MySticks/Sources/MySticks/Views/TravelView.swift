import SwiftUI
import ServiceManagement

struct TravelView: View {
    @Bindable var store: StickStore
    let stick: StickDevice
    @State private var preset: TravelPreset = .hotel
    @State private var location = ""
    @State private var gateway = ""
    @State private var hotspotGateway = ""
    @AppStorage("mysticks.menuOnly") private var menuOnly = false
    @State private var domain = ""
    @State private var login = SMAppService.mainApp.status == .enabled

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                paths
                plans
                failover
                positioning
                history
                Toggle("仅在菜单栏常驻，隐藏 Dock 图标", isOn: $menuOnly)
                    .onChange(of: menuOnly) { _, enabled in NSApp.setActivationPolicy(enabled ? .accessory : .regular) }
                Toggle("登录 Mac 时启动 MySticks",isOn:$login)
                    .onChange(of:login) { _, enabled in
                        guard enabled != (SMAppService.mainApp.status == .enabled) else { return }
                        do {
                            if enabled { try SMAppService.mainApp.register() }
                            else { try SMAppService.mainApp.unregister() }
                        } catch {
                            login = SMAppService.mainApp.status == .enabled
                            store.showToast("请在系统设置中检查登录项权限")
                        }
                    }
            }.padding(20)
        }
        .onChange(of:stick.id) { _,_ in store.dnsResult = ""; gateway = ""; hotspotGateway = ""; domain = "" }
    }
    private func panel<Content: View>(_ title:String, _ icon:String,@ViewBuilder content:()->Content)->some View {
        VStack(alignment:.leading,spacing:12) {
            Label(title,systemImage:icon).font(.headline)
            content()
        }.padding(18).frame(maxWidth:.infinity, alignment:.leading).background(NativeCardBackground())
    }
    private func state(_ value:Bool?) -> String {
        guard let value else { return "待验证" }
        return value ? "可达" : "未响应"
    }
    private var paths: some View {
        panel("出发前自检","checkmark.circle") {
            Text(stick.isConnected ? stick.paths.caption : "等待设备连接")
                .font(.title2.weight(.semibold))
            Grid(alignment:.leading,horizontalSpacing:26,verticalSpacing:8) {
                GridRow {
                    Text("默认路由").foregroundStyle(.secondary)
                    Text(stick.paths.defaultInterface.isEmpty ? "待验证" : stick.paths.defaultInterface)
                    Text("223.5.5.5").foregroundStyle(.secondary)
                    Text(stick.paths.domestic.isEmpty ? "待验证" : stick.paths.domestic)
                }
                GridRow {
                    Text("1.1.1.1").foregroundStyle(.secondary)
                    Text(stick.paths.internet.isEmpty ? "待验证" : stick.paths.internet)
                    Text("USB").foregroundStyle(.secondary)
                    Text(stick.paths.usb.isEmpty ? "未就绪" : stick.paths.usb)
                }
                GridRow {
                    Text("蜂窝直连").foregroundStyle(.secondary)
                    Text(state(stick.cellularReachable))
                    Text("回家探测").foregroundStyle(.secondary)
                    Text(state(stick.homeReachable))
                }
                GridRow {
                    Text("SIM").foregroundStyle(.secondary)
                    Text(stick.isSIMMissing ? "请检查" : stick.registrationLabel)
                    Text("热点").foregroundStyle(.secondary)
                    Text(stick.hotspot.enabled ? "开启" : "关闭")
                }
                GridRow {
                    Text("月剩余").foregroundStyle(.secondary)
                    Text(String(format:"%.2f GB",max(0,stick.monthlyLimitGB-stick.monthlyUsedGB)))
                    Text("时钟偏差").foregroundStyle(.secondary)
                    Text("\(stick.systemTimeDriftSec) s")
                }
                GridRow {
                    Text("最近握手").foregroundStyle(.secondary)
                    if stick.wgHandshake > 0 {
                        Text(Date(timeIntervalSince1970:Double(stick.wgHandshake)),style:.relative)
                    } else { Text("待验证") }
                    Text("独立模式").foregroundStyle(.secondary)
                    Text(stick.standalone == "inbox" ? "收信" : (stick.standalone == "sta" ? "上级 Wi-Fi" : "自动热点"))
                }
            }.font(.subheadline.monospacedDigit())
            preflightList
            if stick.paths.virtualRoute {
                Label("检测到 Mac 虚拟隧道，公网目标可能绕过默认路由。已暂停自动接管。", systemImage:"point.3.connected.trianglepath.dotted")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text(stick.sensorValues.isEmpty ? "系统未提供温度或供电读数" : "硬件读数  " + stick.sensorValues)
                .font(.caption).foregroundStyle(stick.temperatureC >= 75 ? Color.orange : Color.secondary)
            if !stick.wwanIPv6.isEmpty { Text("蜂窝 IPv6  \(stick.wwanIPv6)").font(.caption).textSelection(.enabled) }
            Text("按 IPv4 目标查询系统路由。家庭目标 \(stick.paths.target.isEmpty ? "未设置" : stick.paths.target)，未验证 IPv6 隧道。").font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("家庭域名，如 nas.home.arpa",text:$domain)
                Button("用 Mac 解析") { store.checkDomain(domain) }.disabled(domain.isEmpty || store.demoModeEnabled)
                Text(store.dnsResult).font(.caption)
            }
            ForEach([stick.trafficWarning,stick.archiveError].filter{!$0.isEmpty},id:\.self) { Text($0).foregroundStyle(.orange) }
        }
    }
    @ViewBuilder private var preflightList: some View {
        Divider()
        HStack {
            Text("设备自检").font(.subheadline.weight(.semibold))
            if let report = store.preflight[stick.id] {
                Text(report.verdict).font(.caption.weight(.semibold))
                    .foregroundStyle(report.ready ? Color.green : Color.orange)
                Text(Date(timeIntervalSince1970: Double(report.checkedAt)), style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(store.preflightRunning == stick.id ? "检查中…" : "运行自检") { store.runPreflight(for: stick.id) }
                .disabled(!stick.isConnected || store.preflightRunning != nil || store.demoModeEnabled)
        }
        if let report = store.preflight[stick.id] {
            ForEach(report.items) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: PreflightReport.symbol(item.status))
                        .foregroundStyle(item.status == "ok" ? Color.green : (item.status == "unknown" ? Color.secondary : Color.orange))
                    Text(item.title).frame(width: 72, alignment: .leading)
                    Text(item.detail).foregroundStyle(.secondary).textSelection(.enabled)
                }.font(.caption)
            }
        }
    }
    private var plans: some View {
        panel("出行预设","suitcase") {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3),spacing:8) {
                ForEach(TravelPreset.allCases) { p in
                    Button { preset=p } label: {
                        Label(p.rawValue,systemImage:p.icon).frame(maxWidth:.infinity).padding(.vertical,6)
                    }.buttonStyle(.bordered).tint(preset==p ? .accentColor : .secondary)
                }
            }
            Text(preset.detail).foregroundStyle(.secondary)
            if !stick.standby && stick.isLiveHardware && store.sticks.filter({ $0.isLiveHardware }).count > 1 {
                let gateway = FailoverPair.standbyGateway(slot: DeviceRegistry().slot(for: stick.id))
                Button("设为备用棒 · \(gateway)") {
                    let wg = stick.wgConfigured ? "home" : ""
                    store.startPlan(NetworkPlan(route:"reserve", work:"hybrid", wg:wg, standalone:"auto", gateway:gateway), id:stick.id)
                }
                Text("保留本棒身份和密钥，开启 USB 与热点，不下发默认或家庭路由。配置过单 Peer 隧道时一并启用。90 秒内确认。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("不修改漫游许可。切换可能短暂断网。").font(.caption)
                Spacer()
                Button("试用 90 秒") { store.startPlan(preset.plan,id:stick.id) }.buttonStyle(.borderedProminent)
                    .disabled(stick.isRoaming && !preset.plan.route.isEmpty)
            }
            Divider()
            HStack {
                TextField("USB 网关，如 10.167.9.1/24",text:$gateway)
                Button("试用新网段") { store.startPlan(NetworkPlan(gateway:gateway),id:stick.id) }.disabled(gateway.isEmpty)
            }
            HStack {
                TextField("热点网关，如 10.43.0.1/24", text: $hotspotGateway)
                Button("试用热点网段") {
                    store.startPlan(NetworkPlan(hotspot_gateway: hotspotGateway), id: stick.id)
                }.disabled(hotspotGateway.isEmpty || stick.wifiRole != .hotspotAP)
            }
            Text("通过 USB 调整已开启的热点。连接会短暂中断，请重新连接并核对新地址和证书指纹。")
                .font(.caption).foregroundStyle(.secondary)
        }.disabled(!stick.isConnected || store.demoModeEnabled || store.isBusyAction || stick.trialUntil != 0)
    }
    private var failover: some View {
        panel("故障接管","arrow.triangle.swap") {
            Toggle("Mac 断开 Wi-Fi 后自动使用 4G",isOn:$store.autoSwitch4GOnWiFiLoss)
            Stepper("本次自动接管预算  \(store.autoBudgetMB) MB",value:$store.autoBudgetMB,in:100...10000,step:100)
            Toggle("1917 离线时尝试切换至 1679",isOn:$store.enableStandby)
            Text("备用棒需先应用“备用宽带”预设，并通过蜂窝和家庭探测。漫游时不自动接管。预算由 Mac 运行期间检查，可能延迟，不能作为运营商硬限额。")
                .font(.caption).foregroundStyle(.secondary)
            if !store.assistantNote.isEmpty { Text(store.assistantNote).foregroundStyle(.blue) }
        }
    }
    private var positioning: some View {
        let samples = store.positions[stick.id] ?? []
        let best = samples.filter{$0.sinr.count >= 4}.max{$0.score < $1.score}
        return panel("摆位对比","antenna.radiowaves.left.and.right") {
            HStack {
                TextField("位置，如窗边、书桌",text:$location)
                Button(store.measuring ? "采样中…" : "采样 32 秒") {
                    store.measurePosition(location,id:stick.id)
                }.disabled(location.isEmpty || store.measuring || !stick.isConnected || store.demoModeEnabled)
                Button("清空") { store.positions[stick.id]=[] }.disabled(store.measuring)
            }
            Text("使用基带样本，不发起测速。优先选择 SINR 较高、RSRQ 波动较小的位置，至少需要 4 个样本。").font(.caption).foregroundStyle(.secondary)
            ForEach(samples) { item in
                HStack {
                    VStack(alignment:.leading) {
                        Text(item.name).bold()
                        Text("\(item.cell) · \(item.sinr.count) 次").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(item.description).monospacedDigit()
                    if best?.id==item.id && samples.filter({$0.sinr.count>=4}).count>1 { Text("推荐").foregroundStyle(.green) }
                }
            }
        }
    }
    private var history: some View {
        panel("网络时间线","clock.arrow.circlepath") {
            if stick.networkEvents.isEmpty { Text("暂无变化").foregroundStyle(.secondary) }
            ForEach(Array(stick.networkEvents.reversed().enumerated()),id:\.offset) { _, event in
                HStack(spacing:18) {
                    Text(Date(timeIntervalSince1970:Double(event.at)),format:.dateTime.month().day().hour().minute().second())
                        .monospacedDigit().foregroundStyle(.secondary)
                    Text(event.message)
                }
            }
        }
    }
}

struct NetworkTrialBar: View {
    @Bindable var store: StickStore
    var body: some View {
        ForEach(store.sticks.filter { $0.isConnected && $0.trialUntil > 0 }) { stick in
            HStack {
                Label("\(stick.label) · 网络试用",systemImage:"timer")
                if stick.trialUntil > 1 { Text(Date(timeIntervalSince1970:Double(stick.trialUntil)), style:.timer) }
                else { Text("回退未完成，请重试") }
                Spacer()
                Button("恢复原设置") { store.startPlan(NetworkPlan(action:"rollback"),id:stick.id) }
                Button("保留") { store.startPlan(NetworkPlan(action:"confirm"),id:stick.id) }
                    .buttonStyle(.borderedProminent).disabled(stick.trialUntil == 1)
            }.padding(12).background(.orange.opacity(0.1)).disabled(store.isBusyAction)
        }
    }
}
