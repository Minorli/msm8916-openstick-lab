import Charts
import SwiftUI

extension OverviewView {
    var agentSyncBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .font(.title2)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(stick.agentSyncState.badgeText)
                    .font(.subheadline.weight(.semibold))
                Text(stick.agentSyncState.detail ?? L("更新前校验应用包，完成后核对设备上的文件与运行版本。", "Verifies bundle integrity before upload and confirms disk and live hashes afterward."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if stick.agentSyncState.needsAction {
                Button(L("立即更新", "Update Now")) { store.deployOrUpgradeAgent(for: stick.id) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(store.isBusyAction || stick.trialUntil != 0)
            } else if store.isBusyAction {
                ProgressView().controlSize(.small)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.blue.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.blue.opacity(0.2), lineWidth: 0.75))
    }

    var heroCard: some View {
        HStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: stick.isConnected
                                ? [stick.accentColor.opacity(0.22), stick.accentColor.opacity(0.07)]
                                : [Color.secondary.opacity(0.12), Color.secondary.opacity(0.05)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 60, height: 60)
                Image(systemName: stick.isConnected ? "antenna.radiowaves.left.and.right" : "cable.connector.slash")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(stick.isConnected ? stick.accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text("\(stick.label) · \(stick.nickname)")
                        .font(.title3.weight(.semibold))

                    statusBadge(text: primaryStatusText, color: primaryStatusColor)

                    if stick.isConnected && stick.isRoaming {
                        statusBadge(text: L("漫游中", "Roaming"), color: .orange)
                    }

                    if stick.isConnected && stick.wgActive {
                        statusBadge(
                            text: "WG · \(stick.wgEgressMode.shortLabel)",
                            color: stick.wgEgressMode == .globalHome ? .purple : .blue
                        )
                    }
                }

                Text(networkSummaryLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(L("USB \(stick.managementIP) · Wi-Fi \(stick.wifiIP) · 蜂窝 \(stick.ipAddress)",
                       "USB \(stick.managementIP) · Wi-Fi \(stick.wifiIP) · Cell \(stick.ipAddress)"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                if stick.isConnected {
                    Button {
                        store.selectedSection = .travel
                    } label: {
                        if let report = store.preflight[stick.id] {
                            let verdict = MacChecks.verdict(report.items + MacChecks.items(for: stick))
                            Label(L("自检：\(verdict.text)", "Preflight: \(verdict.text)"), systemImage: verdict.ready ? "checkmark.seal" : "exclamationmark.triangle")
                                .foregroundStyle(verdict.ready ? Color.green : Color.orange)
                        } else {
                            Label(L("尚未运行出发前自检", "Run pre-departure check"), systemImage: "checklist")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .help(L("在「出行」中查看自检清单", "Open checklist in Travel"))
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 6) {
                SignalBarsView(bars: stick.isConnected && !stick.airplaneMode && !stick.isSIMMissing ? stick.rf.signalBars : 0)
                Text("\(stick.workMode.title) · \(stick.usbProtocol.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    var primaryStatusText: String {
        if !stick.isConnected { return L("离线", "Offline") }
        if stick.airplaneMode { return L("飞行模式", "Airplane Mode") }
        if stick.isBasebandBooting { return L("基带初始化", "Booting Modem") }
        if stick.isSIMMissing { return L("未插卡", "No SIM") }
        if !stick.dataAllowed { return L("数据已关", "Data Off") }
        if !stick.dataEnabled { return L("等待连接", "Connecting") }
        return stick.rf.networkType.isEmpty ? L("已连接", "Connected") : stick.rf.networkType
    }

    var primaryStatusColor: Color {
        if !stick.isConnected { return .secondary }
        if stick.isBasebandBooting { return .blue }
        if stick.airplaneMode || stick.isSIMMissing || !stick.dataEnabled { return .orange }
        return .green
    }

    var networkSummaryLine: String {
        if !stick.isConnected { return L("未检测到已连接的设备", "No connected stick detected") }
        if stick.isBasebandBooting { return L("正在冷启动初始化基带并自动搜网，通常需 15–30 秒…", "Cold-booting baseband and searching for network (~15–30s)…") }
        var parts = [stick.carrier]
        if !stick.isSIMMissing && !stick.rf.band.isEmpty && stick.rf.band != "—" {
            parts.append(stick.rf.band)
        }
        if !stick.apn.isEmpty && stick.apn != "未配置" {
            parts.append("APN \(stick.apn)")
        }
        return parts.joined(separator: " · ")
    }

    var throughputChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("实时速率", "Live Throughput"))
                    .font(.headline)
                Spacer()
                HStack(spacing: 8) {
                    speedTestButton(title: L("国内测速", "CN Speed"), region: "cn")
                    speedTestButton(title: L("国际测速", "Global Speed"), region: "global")
                    Divider().frame(height: 14)
                    legendDot(color: .blue, label: L("下行", "Down"))
                    legendDot(color: .teal, label: L("上行", "Up"))
                }
            }

            if store.speedTestCN != nil || store.speedTestGlobal != nil {
                HStack(spacing: 10) {
                    if let cn = store.speedTestCN {
                        speedResultChip(title: L("国内", "CN"), result: cn, tint: .blue)
                    }
                    if let gl = store.speedTestGlobal {
                        speedResultChip(title: L("国际", "Global"), result: gl, tint: .purple)
                    }
                    Spacer()
                }
            }

            Chart {
                ForEach(stick.trafficHistory) { sample in
                    AreaMark(
                        x: .value(L("时间", "Time"), sample.timestamp),
                        y: .value(L("下行", "Download"), sample.downloadMbps)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.blue.opacity(0.22), .blue.opacity(0.01)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value(L("时间", "Time"), sample.timestamp),
                        y: .value(L("下行", "Download"), sample.downloadMbps),
                        series: .value(L("方向", "Direction"), L("下行", "Download"))
                    )
                    .foregroundStyle(.blue)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value(L("时间", "Time"), sample.timestamp),
                        y: .value(L("上行", "Upload"), sample.uploadMbps),
                        series: .value(L("方向", "Direction"), L("上行", "Upload"))
                    )
                    .foregroundStyle(.teal)
                    .lineStyle(StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
                    .interpolationMethod(.catmullRom)
                }
            }
            .chartYAxisLabel("Mbps")
            .chartXAxis(.hidden)
            .frame(height: 165)
        }
        .cardStyle()
    }

    var quotaCard: some View {
        let ratio = min(1.0, stick.monthlyUsedGB / max(1.0, stick.monthlyLimitGB))

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("流量", "Data Usage"))
                    .font(.headline)
                Spacer()
                Menu {
                    ForEach([20.0, 40.0, 60.0, 100.0, 200.0], id: \.self) { gb in
                        Button(L("月配额 \(Int(gb)) GB", "Monthly Quota \(Int(gb)) GB")) {
                            store.setMonthlyQuota(gb, for: stick.id)
                        }
                    }
                    Divider()
                    Button(L("清零本月统计", "Reset Monthly Counter"), role: .destructive) {
                        store.resetMonthlyTraffic(for: stick.id)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(String(format: "%.1f%%", ratio * 100))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                    }
                    .font(.subheadline.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            ProgressView(value: ratio)
                .tint(ratio > 0.85 ? .orange : .blue)

            HStack {
                Text(L("本月 \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB))", "This Month \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB))"))
                    .font(.subheadline.weight(.medium).monospacedDigit())
                Spacer()
                Text(L("配额 \(Int(stick.monthlyLimitGB)) GB", "Quota \(Int(stick.monthlyLimitGB)) GB"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if stick.dailyTraffic.isEmpty {
                Text(L("产生蜂窝流量后将自动保留近 30 天的按日用量。", "Daily cellular usage for the past 30 days will appear here."))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Chart(stick.dailyTraffic.suffix(14)) { pt in
                    BarMark(
                        x: .value("Date", pt.shortDate),
                        y: .value("MB", pt.totalMB)
                    )
                    .foregroundStyle(Color.blue.gradient)
                    .cornerRadius(4)
                }
                .chartYAxisLabel("MB")
                .frame(height: 110)
            }

            Divider()

            HStack(spacing: 12) {
                Label(L("本次开机 \(StickDevice.formatDataAmount(mb: stick.sessionUsedMB))", "Session \(StickDevice.formatDataAmount(mb: stick.sessionUsedMB))"), systemImage: "arrow.up.arrow.down")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Label(
                    stick.ownNumber.isEmpty
                        ? (stick.activeSIMSlot == 1 ? L("外置卡槽", "External SIM") : L("板载贴片卡", "Onboard eSIM"))
                        : StickDevice.maskSensitive(stick.ownNumber, keepPrefix: 5, keepSuffix: 3),
                    systemImage: "simcard"
                )
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeCardBackground())
    }

    var quickActionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("快捷控制", "Quick Controls"))
                .font(.headline)

            VStack(spacing: 11) {
                HStack(spacing: 8) {
                    Label(L("Mac 流量", "Mac Route"), systemImage: stick.homeRoutingMode == .full4GAndHome ? "globe.americas" : "arrow.triangle.branch")
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Picker("", selection: Binding(
                        get: { stick.homeRoutingMode },
                        set: { store.switchMacRoutingMode($0, for: stick.id) }
                    )) {
                        Text(L("仅内网分流", "Split")).tag(HomeRoutingMode.splitHomeOnly)
                        Text(L("全部流量", "Full 4G")).tag(HomeRoutingMode.full4GAndHome)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 224)
                    .disabled(!stick.isConnected || store.isBusyAction)
                }

                HStack(spacing: 8) {
                    Label(L("隧道出口", "Tunnel"), systemImage: stick.wgEgressMode == .globalHome ? "globe" : "lock.shield")
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Picker("", selection: Binding(
                        get: { stick.wgEgressMode },
                        set: { store.setWireGuardEgressMode($0, for: stick.id) }
                    )) {
                        ForEach(WireGuardEgressMode.allCases) { m in
                            Text(m.shortLabel).tag(m)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 224)
                    .disabled(store.isBusyAction)
                }

                HStack(spacing: 8) {
                    Label(L("蜂窝数据", "Cellular Data"), systemImage: "antenna.radiowaves.left.and.right")
                        .font(.subheadline)
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { stick.dataAllowed },
                        set: { _ in store.toggleCellularData(for: stick.id) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!stick.isConnected || stick.airplaneMode || stick.isSIMMissing)
                }

                HStack(spacing: 8) {
                    Label(L("Wi-Fi 热点（\(stick.hotspot.ssid)）", "Hotspot (\(stick.hotspot.ssid))"), systemImage: "personalhotspot")
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { stick.hotspot.enabled },
                        set: { _ in store.toggleHotspot(for: stick.id) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!stick.isConnected)
                }

                HStack(spacing: 8) {
                    Label(L("飞行模式", "Airplane Mode"), systemImage: "airplane")
                        .font(.subheadline)
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { stick.airplaneMode },
                        set: { _ in store.toggleAirplaneMode(for: stick.id) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!stick.isConnected)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeCardBackground())
    }
}
