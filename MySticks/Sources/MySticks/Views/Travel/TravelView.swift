import SwiftUI

struct TravelView: View {
    @Bindable var store: StickStore
    let stick: StickDevice
    @State private var preset: TravelPreset = .hotel
    @State private var location = ""
    @State private var domain = ""
    @State private var timelinePage = 0
    private let timelinePageSize = 10

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                paths
                plans
                failover
                positioning
                history
            }.padding(20)
        }
        .onAppear {
            store.loadPersistedStickPrefs(for: stick.id)
            domain = store.testDomain(for: stick.id)
        }
        .onChange(of: stick.id) { _, newID in
            store.dnsResult = ""
            store.loadPersistedStickPrefs(for: newID)
            domain = store.testDomain(for: newID)
            timelinePage = 0
        }
    }
    private func state(_ value:Bool?) -> String {
        guard let value else { return "待验证" }
        return value ? "可达" : "未响应"
    }
    private var paths: some View {
        PanelCard("出发前自检","checkmark.circle") {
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
            if stick.paths.homeHijackedByTUN {
                Label("Mac 虚拟隧道（\(stick.paths.home)）劫持了家庭目标 \(stick.paths.target)，请在 Clash/VPN TUN 排除该网段。", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if stick.paths.virtualRoute && stick.wgEgressMode == .globalHome && stick.wgActive {
                Label("棒子已开启全局走家且 Mac 正在运行虚拟隧道（\(stick.paths.virtualTunnelInterface)），存在双重代理；建议二选一。", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption).foregroundStyle(.orange)
            } else if stick.paths.virtualRoute {
                let tun = stick.paths.virtualTunnelInterface
                let underlay = (!stick.paths.defaultInterface.isEmpty && !stick.paths.defaultInterface.hasPrefix("utun"))
                    ? "（底层 \(stick.paths.defaultInterface)）" : ""
                Label("与 Mac 虚拟隧道并行：公网经 \(tun)\(underlay)，回家\(stick.paths.viaUSB ? "直走 \(stick.paths.usb)" : "待验证")。", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(stick.sensorValues.isEmpty ? "系统未提供温度或供电读数" : "硬件读数  " + stick.sensorValues)
                .font(.caption).foregroundStyle(stick.temperatureC >= 75 ? Color.orange : Color.secondary)
            if !stick.wwanIPv6.isEmpty { Text("蜂窝 IPv6  \(stick.wwanIPv6)").font(.caption).textSelection(.enabled) }
            Text("按 IPv4 目标查询系统路由。家庭目标 \(stick.paths.target.isEmpty ? "未设置" : stick.paths.target)，未验证 IPv6 隧道。").font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("家庭域名，如 nas.home.arpa", text: $domain)
                    .onChange(of: domain) { _, v in store.setTestDomain(v, for: stick.id) }
                Button("用 Mac 解析") { store.checkDomain(domain) }.disabled(domain.isEmpty || store.demoModeEnabled)
                Text(store.dnsResult).font(.caption)
            }
            ForEach([stick.trafficWarning,stick.archiveError].filter{!$0.isEmpty},id:\.self) { Text($0).foregroundStyle(.orange) }
        }
    }
    @ViewBuilder private var preflightList: some View {
        Divider()
        let report = store.preflight[stick.id]
        let items = (report?.items ?? []) + (report == nil ? [] : MacChecks.items(for: stick))
        HStack {
            Text("出发前清单").font(.subheadline.weight(.semibold))
            if let report {
                let verdict = MacChecks.verdict(items)
                Text(verdict.text).font(.caption.weight(.semibold))
                    .foregroundStyle(verdict.ready ? Color.green : Color.orange)
                Text(Date(timeIntervalSince1970: Double(report.checkedAt)), style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if stick.supports("preflight.v1") {
                Button(store.preflightRunning == stick.id ? "检查中…" : "运行自检") { store.runPreflight(for: stick.id) }
                    .disabled(!stick.isConnected || store.preflightRunning != nil || store.demoModeEnabled)
            } else {
                Text("需要 stickd 1.2 或更高版本").font(.caption).foregroundStyle(.secondary)
            }
        }
        ForEach(items) { item in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: PreflightReport.symbol(item.status))
                    .foregroundStyle(item.status == "ok" ? Color.green : (item.status == "unknown" ? Color.secondary : Color.orange))
                Text(item.title).frame(width: 84, alignment: .leading)
                Text(item.detail).foregroundStyle(.secondary).textSelection(.enabled)
                if item.id.hasPrefix("mac.") {
                    Text("Mac").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).background(Capsule().fill(.primary.opacity(0.06)))
                }
            }.font(.caption)
        }
    }
    private var plans: some View {
        PanelCard("场景预设","suitcase") {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3),spacing:8) {
                ForEach(TravelPreset.allCases) { p in
                    Button { preset=p } label: {
                        Label(p.rawValue,systemImage:p.icon).frame(maxWidth:.infinity).padding(.vertical,6)
                    }.buttonStyle(.bordered).tint(preset==p ? .accentColor : .secondary)
                }
            }
            Text(preset.detail).foregroundStyle(.secondary)
            HStack {
                Text("不修改漫游许可。切换可能短暂断网。").font(.caption)
                Spacer()
                Button("试用 90 秒") { store.startPlan(preset.plan,id:stick.id) }.buttonStyle(.borderedProminent)
                    .disabled(stick.isRoaming && !preset.plan.route.isEmpty)
            }
            Text("USB 与热点网段的试用在「网络 → USB / Wi-Fi」中。")
                .font(.caption).foregroundStyle(.secondary)
        }.disabled(!stick.isConnected || store.demoModeEnabled || store.isBusyAction || stick.trialUntil != 0)
    }
    private var failover: some View {
        PanelCard("断网自动接管","arrow.triangle.swap") {
            Toggle("Mac 断开 Wi-Fi 后自动使用 4G", isOn: Binding(
                get: { store.autoFailoverEnabled(for: stick.id) },
                set: { store.setAutoFailover($0, for: stick.id) }
            ))
            Stepper("本次自动接管预算  \(store.autoBudgetMB(for: stick.id)) MB", value: Binding(
                get: { store.autoBudgetMB(for: stick.id) },
                set: { store.setAutoBudgetMB($0, for: stick.id) }
            ), in: 100...10000, step: 100)
            Text("按当前棒子独立持久化保存。漫游时不自动接管；预算由 Mac 运行期间检查，不能作为运营商硬限额。")
                .font(.caption).foregroundStyle(.secondary)
            if !store.assistantNote.isEmpty { Text(store.assistantNote).foregroundStyle(.blue) }
        }
    }
    private var positioning: some View {
        let samples = store.positionsForStick(stick.id)
        let best = samples.filter{$0.sinr.count >= 4}.max{$0.score < $1.score}
        return PanelCard("摆位对比","antenna.radiowaves.left.and.right") {
            HStack {
                TextField("位置，如窗边、书桌",text:$location)
                Button(store.measuring ? "采样中…" : "采样 32 秒") {
                    store.measurePosition(location,id:stick.id)
                }.disabled(location.isEmpty || store.measuring || !stick.isConnected || store.demoModeEnabled)
                Button("清空") { store.clearPositions(for: stick.id) }.disabled(store.measuring)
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
        let all = Array(stick.networkEvents.reversed())
        let pageCount = max(1, (all.count + timelinePageSize - 1) / timelinePageSize)
        let safePage = min(max(0, timelinePage), pageCount - 1)
        let start = safePage * timelinePageSize
        let end = min(all.count, start + timelinePageSize)
        let slice = start < end ? Array(all[start..<end]) : []
        return PanelCard("网络时间线","clock.arrow.circlepath") {
            if all.isEmpty {
                Text("暂无变化").foregroundStyle(.secondary)
            } else {
                ForEach(Array(slice.enumerated()), id: \.offset) { _, event in
                    HStack(spacing: 18) {
                        Text(Date(timeIntervalSince1970: Double(event.at)), format: .dateTime.month().day().hour().minute().second())
                            .monospacedDigit().foregroundStyle(.secondary)
                        Text(event.message)
                    }
                }
                if pageCount > 1 {
                    Divider()
                    HStack {
                        Text("第 \(safePage + 1) / \(pageCount) 页 · 共 \(all.count) 条")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("上一页") { timelinePage = max(0, safePage - 1) }
                            .controlSize(.small)
                            .disabled(safePage == 0)
                        Button("下一页") { timelinePage = min(pageCount - 1, safePage + 1) }
                            .controlSize(.small)
                            .disabled(safePage >= pageCount - 1)
                    }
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
