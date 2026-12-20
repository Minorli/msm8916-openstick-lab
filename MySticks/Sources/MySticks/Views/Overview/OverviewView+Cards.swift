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
                Text(stick.agentSyncState.detail ?? "更新前校验应用包，完成后核对设备上的文件与运行版本。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if stick.agentSyncState.needsAction {
                Button("立即更新") { store.deployOrUpgradeAgent(for: stick.id) }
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
                        statusBadge(text: "漫游中", color: .orange)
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

                Text("USB \(stick.managementIP) · Wi-Fi \(stick.wifiIP) · 蜂窝 \(stick.ipAddress)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)

                if stick.isConnected {
                    Button {
                        store.selectedSection = .travel
                    } label: {
                        if let report = store.preflight[stick.id] {
                            let verdict = MacChecks.verdict(report.items + MacChecks.items(for: stick))
                            Label("自检：\(verdict.text)", systemImage: verdict.ready ? "checkmark.seal" : "exclamationmark.triangle")
                                .foregroundStyle(verdict.ready ? Color.green : Color.orange)
                        } else {
                            Label("尚未运行出发前自检", systemImage: "checklist")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .help("在「出行」中查看自检清单")
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 6) {
                SignalBarsView(bars: stick.isConnected && !stick.airplaneMode && !stick.isSIMMissing ? stick.rf.signalBars : 0)
                Text("\(stick.workMode.rawValue) · \(stick.usbProtocol.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    var primaryStatusText: String {
        if !stick.isConnected { return "离线" }
        if stick.airplaneMode { return "飞行模式" }
        if stick.isBasebandBooting { return "基带初始化" }
        if stick.isSIMMissing { return "未插卡" }
        if !stick.dataAllowed { return "数据已关" }
        if !stick.dataEnabled { return "等待连接" }
        return stick.rf.networkType.isEmpty ? "已连接" : stick.rf.networkType
    }

    var primaryStatusColor: Color {
        if !stick.isConnected { return .secondary }
        if stick.isBasebandBooting { return .blue }
        if stick.airplaneMode || stick.isSIMMissing || !stick.dataEnabled { return .orange }
        return .green
    }

    var networkSummaryLine: String {
        if !stick.isConnected { return "未检测到已连接的设备" }
        if stick.isBasebandBooting { return "正在冷启动初始化基带并自动搜网，通常需 15–30 秒…" }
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
                Text("实时速率")
                    .font(.headline)
                Spacer()
                HStack(spacing: 8) {
                    speedTestButton(title: "国内测速", region: "cn")
                    speedTestButton(title: "国际测速", region: "global")
                    Divider().frame(height: 14)
                    legendDot(color: .blue, label: "下行")
                    legendDot(color: .teal, label: "上行")
                }
            }

            if store.speedTestCN != nil || store.speedTestGlobal != nil {
                HStack(spacing: 10) {
                    if let cn = store.speedTestCN {
                        speedResultChip(title: "国内", result: cn, tint: .blue)
                    }
                    if let gl = store.speedTestGlobal {
                        speedResultChip(title: "国际", result: gl, tint: .purple)
                    }
                    Spacer()
                }
            }

            Chart {
                ForEach(stick.trafficHistory) { sample in
                    AreaMark(
                        x: .value("时间", sample.timestamp),
                        y: .value("下行", sample.downloadMbps)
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
                        x: .value("时间", sample.timestamp),
                        y: .value("下行", sample.downloadMbps),
                        series: .value("方向", "下行")
                    )
                    .foregroundStyle(.blue)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value("时间", sample.timestamp),
                        y: .value("上行", sample.uploadMbps),
                        series: .value("方向", "上行")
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
                Text("流量")
                    .font(.headline)
                Spacer()
                Menu {
                    ForEach([20.0, 40.0, 60.0, 100.0, 200.0], id: \.self) { gb in
                        Button("月配额 \(Int(gb)) GB") {
                            store.setMonthlyQuota(gb, for: stick.id)
                        }
                    }
                    Divider()
                    Button("清零本月统计", role: .destructive) {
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
                Text("本月 \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB))")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                Spacer()
                Text("配额 \(Int(stick.monthlyLimitGB)) GB")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if stick.dailyTraffic.isEmpty {
                Text("产生蜂窝流量后将自动保留近 30 天的按日用量。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Chart(stick.dailyTraffic.suffix(14)) { pt in
                    BarMark(
                        x: .value("日期", pt.shortDate),
                        y: .value("流量 (MB)", pt.totalMB)
                    )
                    .foregroundStyle(Color.blue.gradient)
                    .cornerRadius(4)
                }
                .chartYAxisLabel("MB")
                .frame(height: 110)
            }

            Divider()

            HStack(spacing: 12) {
                Label("本次开机 \(StickDevice.formatDataAmount(mb: stick.sessionUsedMB))", systemImage: "arrow.up.arrow.down")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Label(
                    stick.ownNumber.isEmpty
                        ? (stick.activeSIMSlot == 1 ? "外置卡槽" : "板载贴片卡")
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
            Text("快捷控制")
                .font(.headline)

            VStack(spacing: 11) {
                HStack(spacing: 8) {
                    Label("隧道出口", systemImage: stick.wgEgressMode == .globalHome ? "globe" : "lock.shield")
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
                    .frame(width: 210)
                    .disabled(store.isBusyAction)
                }

                HStack(spacing: 8) {
                    Label("蜂窝数据", systemImage: "antenna.radiowaves.left.and.right")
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
                    Label("Wi-Fi 热点（\(stick.hotspot.ssid)）", systemImage: "personalhotspot")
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
                    Label("飞行模式", systemImage: "airplane")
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
