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
                if store.canControlClashAPI {
                    clashAssist
                }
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
        guard let value else { return L("待验证", "Pending") }
        return value ? L("可达", "Reachable") : L("未响应", "Unreachable")
    }
    private var paths: some View {
        PanelCard(L("出发前自检", "Pre-Departure Check"),"checkmark.circle") {
            Text(stick.isConnected ? stick.paths.caption : L("等待设备连接", "Waiting for stick"))
                .font(.title2.weight(.semibold))
            Grid(alignment:.leading,horizontalSpacing:26,verticalSpacing:8) {
                GridRow {
                    Text(L("默认路由", "Default Route")).foregroundStyle(.secondary)
                    Text(stick.paths.defaultInterface.isEmpty ? L("待验证", "Pending") : stick.paths.defaultInterface)
                    Text("223.5.5.5").foregroundStyle(.secondary)
                    Text(stick.paths.domestic.isEmpty ? L("待验证", "Pending") : stick.paths.domestic)
                }
                GridRow {
                    Text("1.1.1.1").foregroundStyle(.secondary)
                    Text(stick.paths.internet.isEmpty ? L("待验证", "Pending") : stick.paths.internet)
                    Text("USB").foregroundStyle(.secondary)
                    Text(stick.paths.usb.isEmpty ? L("未就绪", "Not Ready") : stick.paths.usb)
                }
                GridRow {
                    Text(L("蜂窝直连", "Cellular")).foregroundStyle(.secondary)
                    Text(state(stick.cellularReachable))
                    Text(L("回家探测", "Home Probe")).foregroundStyle(.secondary)
                    Text(state(stick.homeReachable))
                }
                GridRow {
                    Text("SIM").foregroundStyle(.secondary)
                    Text(stick.isSIMMissing ? L("请检查", "Check SIM") : stick.registrationLabel)
                    Text(L("热点", "Hotspot")).foregroundStyle(.secondary)
                    Text(stick.hotspot.enabled ? L("开启", "On") : L("关闭", "Off"))
                }
                GridRow {
                    Text(L("月剩余", "Quota Left")).foregroundStyle(.secondary)
                    Text(String(format:"%.2f GB",max(0,stick.monthlyLimitGB-stick.monthlyUsedGB)))
                    Text(L("时钟偏差", "Clock Drift")).foregroundStyle(.secondary)
                    Text("\(stick.systemTimeDriftSec) s")
                }
                GridRow {
                    Text(L("最近握手", "WG Handshake")).foregroundStyle(.secondary)
                    if stick.wgHandshake > 0 {
                        Text(Date(timeIntervalSince1970:Double(stick.wgHandshake)),style:.relative)
                    } else { Text(L("待验证", "Pending")) }
                    Text(L("独立模式", "Standalone")).foregroundStyle(.secondary)
                    Text(stick.standalone == "inbox" ? L("收信", "Inbox") : (stick.standalone == "sta" ? L("上级 Wi-Fi", "Client Wi-Fi") : L("自动热点", "Auto Hotspot")))
                }
            }.font(.subheadline.monospacedDigit())
            preflightList
            if stick.paths.homeHijackedByTUN {
                Label(L("Mac 虚拟隧道（\(stick.paths.home)）劫持了家庭目标 \(stick.paths.target)，请在 Clash/VPN TUN 排除该网段。",
                        "Mac TUN (\(stick.paths.home)) captures home target \(stick.paths.target). Exclude this subnet in Clash/VPN TUN."), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if stick.paths.virtualRoute && stick.wgEgressMode == .globalHome && stick.wgActive {
                Label(L("棒子已开启全局走家且 Mac 正在运行虚拟隧道（\(stick.paths.virtualTunnelInterface)），存在双重代理；建议二选一。",
                        "Both stick Global Home and Mac TUN (\(stick.paths.virtualTunnelInterface)) are active (double VPN). Pick one."), systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption).foregroundStyle(.orange)
            } else if stick.paths.virtualRoute {
                let tun = stick.paths.virtualTunnelInterface
                let underlay = (!stick.paths.defaultInterface.isEmpty && !stick.paths.defaultInterface.hasPrefix("utun"))
                    ? L("（底层 \(stick.paths.defaultInterface)）", " (underlay \(stick.paths.defaultInterface))") : ""
                Label(L("与 Mac 虚拟隧道并行：公网经 \(tun)\(underlay)，回家\(stick.paths.viaUSB ? "直走 \(stick.paths.usb)" : "待验证")。",
                        "Coexisting with Mac TUN: internet via \(tun)\(underlay), home \(stick.paths.viaUSB ? "direct via \(stick.paths.usb)" : "pending")."), systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(stick.sensorValues.isEmpty ? L("系统未提供温度或供电读数", "No thermal or power sensors reported") : L("硬件读数  ", "Sensors  ") + stick.sensorValues)
                .font(.caption).foregroundStyle(stick.temperatureC >= 75 ? Color.orange : Color.secondary)
            if !stick.wwanIPv6.isEmpty { Text(L("蜂窝 IPv6  \(stick.wwanIPv6)", "Cellular IPv6  \(stick.wwanIPv6)")).font(.caption).textSelection(.enabled) }
            Text(L("按 IPv4 目标查询系统路由。家庭目标 \(stick.paths.target.isEmpty ? "未设置" : stick.paths.target)，未验证 IPv6 隧道。",
                   "Queries macOS IPv4 route table. Home target: \(stick.paths.target.isEmpty ? "unset" : stick.paths.target) (IPv6 tunnel not verified).")).font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField(L("家庭域名，如 nas.home.arpa", "Home hostname, e.g. nas.home.arpa"), text: $domain)
                    .onChange(of: domain) { _, v in store.setTestDomain(v, for: stick.id) }
                Button(L("用 Mac 解析", "Resolve on Mac")) { store.checkDomain(domain) }.disabled(domain.isEmpty || store.demoModeEnabled)
                Text(store.dnsResult).font(.caption)
            }
            ForEach([stick.trafficWarning,stick.archiveError].filter{!$0.isEmpty},id:\.self) { Text(L10n.translateDynamic($0)).foregroundStyle(.orange) }
        }
    }
    @ViewBuilder private var preflightList: some View {
        Divider()
        let report = store.preflight[stick.id]
        let items = (report?.items ?? []) + (report == nil ? [] : MacChecks.items(for: stick))
        HStack {
            Text(L("出发前清单", "Preflight Checklist")).font(.subheadline.weight(.semibold))
            if let report {
                let verdict = MacChecks.verdict(items)
                Text(verdict.text).font(.caption.weight(.semibold))
                    .foregroundStyle(verdict.ready ? Color.green : Color.orange)
                Text(Date(timeIntervalSince1970: Double(report.checkedAt)), style: .relative).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if stick.supports("preflight.v1") {
                Button(store.preflightRunning == stick.id ? L("检查中…", "Checking…") : L("运行自检", "Run Check")) { store.runPreflight(for: stick.id) }
                    .disabled(!stick.isConnected || store.preflightRunning != nil || store.demoModeEnabled)
            } else {
                Text(L("需要 stickd 1.2 或更高版本", "Requires stickd 1.2+")).font(.caption).foregroundStyle(.secondary)
            }
        }
        ForEach(items) { item in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: PreflightReport.symbol(item.status))
                    .foregroundStyle(item.status == "ok" ? Color.green : (item.status == "unknown" ? Color.secondary : Color.orange))
                Text(L10n.translateDynamic(item.title)).frame(width: 112, alignment: .leading)
                Text(L10n.translateDynamic(item.detail)).foregroundStyle(.secondary).textSelection(.enabled)
                if item.id.hasPrefix("mac.") {
                    Text("Mac").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).background(Capsule().fill(.primary.opacity(0.06)))
                }
            }.font(.caption)
        }
    }
    private var plans: some View {
        PanelCard(L("场景预设", "Travel Presets"),"suitcase") {
            LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3),spacing:8) {
                ForEach(TravelPreset.allCases) { p in
                    Button { preset=p } label: {
                        Label(p.title,systemImage:p.icon).frame(maxWidth:.infinity).padding(.vertical,6)
                    }.buttonStyle(.bordered).tint(preset==p ? .accentColor : .secondary)
                }
            }
            Text(preset.detail).foregroundStyle(.secondary)
            HStack {
                Text(L("不修改漫游许可。切换可能短暂断网。", "Does not change roaming permission. Switching briefly reconnects.")).font(.caption)
                Spacer()
                Button(L("试用 90 秒", "Try for 90s")) { store.startPlan(preset.plan,id:stick.id) }.buttonStyle(.borderedProminent)
                    .disabled(stick.isRoaming && !preset.plan.route.isEmpty)
            }
            Text(L("USB 与热点网段的试用在「网络 → USB / Wi-Fi」中。", "USB and hotspot subnet trials are in Network → USB / Wi-Fi."))
                .font(.caption).foregroundStyle(.secondary)
        }.disabled(!stick.isConnected || store.demoModeEnabled || store.isBusyAction || stick.trialUntil != 0)
    }
    private var failover: some View {
        PanelCard(L("断网自动接管", "Auto 4G Failover"),"arrow.triangle.swap") {
            HStack {
                Toggle(L("Mac Wi-Fi 断开或无外网时自动使用 4G", "Auto-switch to 4G when Mac Wi-Fi drops or loses internet"), isOn: Binding(
                    get: { store.autoFailoverEnabled(for: stick.id) },
                    set: { store.setAutoFailover($0, for: stick.id) }
                ))
                Spacer()
                Label(store.macWiFiL3State.label, systemImage: store.macWiFiL3State.symbol)
                    .font(.caption)
                    .foregroundStyle(store.macWiFiOnline ? .green : .orange)
            }
            Stepper(L("本次自动接管预算  \(store.autoBudgetMB(for: stick.id)) MB", "Failover session budget  \(store.autoBudgetMB(for: stick.id)) MB"), value: Binding(
                get: { store.autoBudgetMB(for: stick.id) },
                set: { store.setAutoBudgetMB($0, for: stick.id) }
            ), in: 100...10000, step: 100)
            Text(L("开启后会每 15 秒经 \(store.macWiFiInterface) 定向穿透检测真实外网（可识别酒店 Portal 过期与 Wi-Fi 假死，不消耗 4G 流量）；连续 2 次失败自动切 4G，恢复后自动回切分流。按当前棒子独立保存，漫游时不触发。",
                   "Probes real internet every 15s directly over \(store.macWiFiInterface) (detects dead Wi-Fi & expired hotel portals without using 4G). Auto-fails over after 2 failures and auto-restores Split on recovery. Saved per stick; disabled while roaming."))
                .font(.caption).foregroundStyle(.secondary)
            if store.macWiFiL3State == .captivePortal || store.portalAssistState.isWaiting {
                Divider()
                HStack(spacing: 10) {
                    if case .waitingForLogin(let startedAt, let tunSuspended, _) = store.portalAssistState {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tunSuspended
                                 ? L("已挂起 Clash TUN，请在浏览器完成酒店认证…", "Clash TUN suspended; complete hotel login in browser…")
                                 : L("正在监测酒店 Wi-Fi 认证状态…", "Watching for hotel portal login completion…"))
                                .font(.caption.weight(.semibold))
                            Text(startedAt, style: .relative)
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("取消并恢复 TUN", "Cancel & Restore TUN")) {
                            store.cancelHotelPortalAssist()
                        }
                        .controlSize(.small)
                    } else {
                        Label(L("检测到酒店网页认证（Captive Portal）", "Hotel Captive Portal detected"), systemImage: "lock.open.trianglebadge.exclamationmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Spacer()
                        Button(store.canControlClashAPI
                               ? L("挂起 TUN 去认证", "Suspend TUN & Sign In")
                               : L("打开酒店认证页", "Open Portal Page")) {
                            store.startHotelPortalAssist()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
            if !store.assistantNote.isEmpty { Text(store.assistantNote).foregroundStyle(.blue) }
        }
    }

    private var clashAssist: some View {
        PanelCard(L("Clash 联动诊断与治理", "Clash Assisted Diagnostics"), "network.badge.shield.half.filled") {
            HStack(spacing: 8) {
                Button {
                    store.runLatencyAttribution(for: stick.id)
                } label: {
                    Label(store.isRunningLatencyAttribution ? L("测速归因中…", "Probing…") : L("三段延迟归因", "Latency Attribution"), systemImage: "speedometer")
                }
                .controlSize(.small)
                .disabled(store.isRunningLatencyAttribution || store.demoModeEnabled)

                Button {
                    store.runHomeHijackAudit(for: stick.id)
                } label: {
                    Label(store.isRunningHomeHijackAudit ? L("审计中…", "Auditing…") : L("回家劫持溯源", "Home Hijack Audit"), systemImage: "magnifyingglass.circle")
                }
                .controlSize(.small)
                .disabled(store.isRunningHomeHijackAudit || store.demoModeEnabled)

                Button {
                    if store.portalAssistState.isWaiting {
                        store.cancelHotelPortalAssist()
                    } else {
                        store.startHotelPortalAssist()
                    }
                } label: {
                    Label(store.portalAssistState.isWaiting ? L("恢复 TUN", "Restore TUN") : L("酒店认证助手", "Portal Assist"), systemImage: "wifi.exclamationmark")
                }
                .controlSize(.small)
                .disabled(store.demoModeEnabled)

                Button {
                    store.flushClashZombieConnections(for: stick.id)
                } label: {
                    Label(L("清理僵尸连接", "Flush Stale Conns"), systemImage: "bolt.slash")
                }
                .controlSize(.small)
                .disabled(store.demoModeEnabled)
            }

            if let report = store.latencyAttribution {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: report.bottleneck.symbol)
                            .foregroundStyle(report.bottleneck == .allHealthy ? Color.green : Color.orange)
                        Text(report.bottleneck.title).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(report.checkedAt, style: .relative).font(.caption2).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 20) {
                        metricBadge(
                            title: L("酒店 Wi-Fi 直连", "Direct Wi-Fi"),
                            value: report.wifiDirectMs.map { "\(Int($0)) ms" } ?? L("超时 / 离线", "Timeout"),
                            ok: (report.wifiDirectMs ?? 9999) < 350
                        )
                        metricBadge(
                            title: report.proxySelection.map { L("Clash 节点（\($0.node)）", "Clash (\($0.node))") } ?? L("Clash 节点", "Clash Node"),
                            value: report.proxyDelayMs.map { "\(Int($0)) ms" } ?? L("超时 / 未测", "Timeout"),
                            ok: (report.proxyDelayMs ?? 9999) < 600
                        )
                        metricBadge(
                            title: L("4G 回家隧道", "4G Home WG"),
                            value: report.homeTunnelMs.map { "\(Int($0)) ms" } ?? L("未响应", "Unreachable"),
                            ok: (report.homeTunnelMs ?? 9999) < 350
                        )
                    }
                    Text(report.summary).font(.caption)
                    Text(report.advice).font(.caption).foregroundStyle(.secondary)
                }
            }

            if let hijack = store.homeHijackReport {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: hijack.hasIssue ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                            .foregroundStyle(hijack.hasIssue ? Color.orange : Color.green)
                        Text(hijack.hasIssue
                             ? L("发现回家网段被 Clash 规则或隧道命中", "Home Subnet Captured by Clash Rule or TUN")
                             : L("回家网段 Clash 规则审计通过", "Home Subnets Clean in Clash Rules"))
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if !hijack.hijackedConnections.isEmpty {
                            Button(L("清理 \(hijack.hijackedConnections.count) 条被劫持连接", "Flush \(hijack.hijackedConnections.count) Hijacked")) {
                                store.flushHijackedHomeConnections(for: stick.id)
                            }
                            .controlSize(.small)
                        }
                        if hijack.hasIssue {
                            Button(L("复制排除配置", "Copy Exclude YAML")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(hijack.suggestedConfigSnippet, forType: .string)
                                store.showToast(L("已复制 Clash 排除规则与 TUN 排除片段", "Copied Clash exclude rules & TUN snippet"))
                            }
                            .controlSize(.small)
                        }
                    }
                    ForEach(hijack.ruleMatches) { item in
                        HStack(spacing: 6) {
                            Image(systemName: item.isOffending ? "xmark.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(item.isOffending ? Color.orange : Color.green)
                            Text(item.subnet).font(.caption.monospacedDigit().weight(.medium))
                            Text("→").foregroundStyle(.secondary)
                            Text(item.rule.displayText).font(.caption.monospaced())
                                .foregroundStyle(item.isOffending ? Color.orange : Color.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    if !hijack.hijackedConnections.isEmpty {
                        Text(L("当前经 Clash 走代理的回家连接：", "Active home connections routed via Clash:"))
                            .font(.caption.weight(.medium)).foregroundStyle(.orange)
                        ForEach(hijack.hijackedConnections.prefix(5)) { conn in
                            Text("• \(conn.displayTarget)  [\(conn.rule)\(conn.rulePayload.isEmpty ? "" : ",\(conn.rulePayload)")] → \(conn.chains.joined(separator: " → "))")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func metricBadge(title: String, value: String, ok: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(ok ? Color.primary : Color.orange)
        }
    }
    private var positioning: some View {
        let samples = store.positionsForStick(stick.id)
        let best = samples.filter{$0.sinr.count >= 4}.max{$0.score < $1.score}
        return PanelCard(L("摆位对比", "Signal Placement Comparison"),"antenna.radiowaves.left.and.right") {
            HStack {
                TextField(L("位置，如窗边、书桌", "Spot name, e.g. Window, Desk"),text:$location)
                Button(store.measuring ? L("采样中…", "Sampling…") : L("采样 32 秒", "Sample 32s")) {
                    store.measurePosition(location,id:stick.id)
                }.disabled(location.isEmpty || store.measuring || !stick.isConnected || store.demoModeEnabled)
                Button(L("清空", "Clear")) { store.clearPositions(for: stick.id) }.disabled(store.measuring)
            }
            Text(L("使用基带样本，不发起测速。优先选择 SINR 较高、RSRQ 波动较小的位置，至少需要 4 个样本。",
                   "Uses modem RF samples without consuming data. Prefer higher SINR and lower RSRQ jitter (≥4 samples).")).font(.caption).foregroundStyle(.secondary)
            ForEach(samples) { item in
                HStack {
                    VStack(alignment:.leading) {
                        Text(item.name).bold()
                        Text(L("\(item.cell) · \(item.sinr.count) 次", "\(item.cell) · \(item.sinr.count) samples")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(item.description).monospacedDigit()
                    if best?.id==item.id && samples.filter({$0.sinr.count>=4}).count>1 { Text(L("推荐", "Best")).foregroundStyle(.green) }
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
        return PanelCard(L("网络时间线", "Network Timeline"),"clock.arrow.circlepath") {
            if all.isEmpty {
                Text(L("暂无变化", "No events yet")).foregroundStyle(.secondary)
            } else {
                ForEach(Array(slice.enumerated()), id: \.offset) { _, event in
                    HStack(spacing: 18) {
                        Text(Date(timeIntervalSince1970: Double(event.at)), format: .dateTime.month().day().hour().minute().second())
                            .monospacedDigit().foregroundStyle(.secondary)
                        Text(L10n.translateDynamic(event.message))
                    }
                }
                if pageCount > 1 {
                    Divider()
                    HStack {
                        Text(L("第 \(safePage + 1) / \(pageCount) 页 · 共 \(all.count) 条", "Page \(safePage + 1) / \(pageCount) · \(all.count) events"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L("上一页", "Previous")) { timelinePage = max(0, safePage - 1) }
                            .controlSize(.small)
                            .disabled(safePage == 0)
                        Button(L("下一页", "Next")) { timelinePage = min(pageCount - 1, safePage + 1) }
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
                Label(L("\(stick.label) · 网络试用", "\(stick.label) · Network Trial"),systemImage:"timer")
                if stick.trialUntil > 1 { Text(Date(timeIntervalSince1970:Double(stick.trialUntil)), style:.timer) }
                else { Text(L("回退未完成，请重试", "Rollback incomplete; retry")) }
                Spacer()
                Button(L("恢复原设置", "Roll Back")) { store.startPlan(NetworkPlan(action:"rollback"),id:stick.id) }
                Button(L("保留", "Keep")) { store.startPlan(NetworkPlan(action:"confirm"),id:stick.id) }
                    .buttonStyle(.borderedProminent).disabled(stick.trialUntil == 1)
            }.padding(12).background(.orange.opacity(0.1)).disabled(store.isBusyAction)
        }
    }
}
