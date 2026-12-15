import Charts
import SwiftUI

struct OverviewView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if stick.isLiveHardware && stick.agentSyncState.showBanner {
                    agentSyncBanner
                }

                heroCard

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4),
                    spacing: 12
                ) {
                    kpiCard(
                        title: "实时下行",
                        value: stick.isConnected && !stick.airplaneMode && stick.dataEnabled
                            ? String(format: "%.2f", stick.currentDownloadMbps)
                            : "—",
                        unit: "Mbps",
                        footnote: "上行 \(String(format: "%.2f", stick.currentUploadMbps)) Mbps",
                        symbol: "arrow.down.circle.fill",
                        tint: .blue
                    )
                    kpiCard(
                        title: "蜂窝信号",
                        value: stick.isConnected
                            ? (stick.isSIMMissing ? "无卡" : "\(stick.rf.rsrp)")
                            : "—",
                        unit: stick.isSIMMissing ? "" : "dBm",
                        footnote: stick.isSIMMissing
                            ? stick.supportedBands.joined(separator: " / ")
                            : "\(stick.rf.band) · SINR \(String(format: "%.1f", stick.rf.sinr))",
                        symbol: "cellularbars",
                        tint: stick.isSIMMissing ? .orange : .green
                    )
                    kpiCard(
                        title: "今日流量",
                        value: stick.isConnected ? formattedNumberPart(mb: stick.todayUsedMB) : "—",
                        unit: stick.isConnected ? formattedUnitPart(mb: stick.todayUsedMB) : "",
                        footnote: "本月 \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB))",
                        symbol: "arrow.up.arrow.down.circle.fill",
                        tint: .indigo
                    )
                    kpiCard(
                        title: "系统状态",
                        value: stick.isConnected ? "\(stick.memoryUsedMB)" : "—",
                        unit: "/ \(stick.memoryTotalMB) MB",
                        footnote: stick.uptimeSeconds > 0
                            ? "已运行 \(stick.formattedUptime)"
                            : stick.diskSummary,
                        symbol: "memorychip",
                        tint: .teal
                    )
                }

                throughputChartCard

                HStack(alignment: .top, spacing: 14) {
                    quotaCard
                    quickActionsCard
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var agentSyncBanner: some View {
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

    private var heroCard: some View {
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
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 6) {
                SignalBarsView(bars: stick.isConnected && !stick.airplaneMode && !stick.isSIMMissing ? stick.rf.signalBars : 0)
                Text("\(stick.workMode.rawValue) · \(stick.usbProtocol.displayName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var primaryStatusText: String {
        if !stick.isConnected { return "离线" }
        if stick.airplaneMode { return "飞行模式" }
        if stick.isSIMMissing { return "未插卡" }
        if !stick.dataAllowed { return "数据已关" }
        if !stick.dataEnabled { return "等待连接" }
        return stick.rf.networkType.isEmpty ? "已连接" : stick.rf.networkType
    }

    private var primaryStatusColor: Color {
        if !stick.isConnected { return .secondary }
        if stick.airplaneMode || stick.isSIMMissing || !stick.dataEnabled { return .orange }
        return .green
    }

    private var networkSummaryLine: String {
        if !stick.isConnected { return "未检测到已连接的设备" }
        var parts = [stick.carrier]
        if !stick.isSIMMissing && !stick.rf.band.isEmpty && stick.rf.band != "—" {
            parts.append(stick.rf.band)
        }
        if !stick.apn.isEmpty && stick.apn != "未配置" {
            parts.append("APN \(stick.apn)")
        }
        return parts.joined(separator: " · ")
    }

    private var throughputChartCard: some View {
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
        .padding(18)
        .background(NativeCardBackground())
    }

    private var quotaCard: some View {
        let ratio = min(1.0, stick.monthlyUsedGB / max(1.0, stick.monthlyLimitGB))

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("流量统计")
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

    private var quickActionsCard: some View {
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

    private func kpiCard(
        title: String,
        value: String,
        unit: String,
        footnote: String,
        symbol: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Image(systemName: symbol)
                    .font(.subheadline)
                    .foregroundStyle(tint)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                Text(unit)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(footnote)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeCardBackground())
    }

    private func formattedNumberPart(mb: Double) -> String {
        if mb < 0.1 { return "0" }
        if mb >= 1024.0 { return String(format: "%.2f", mb / 1024.0) }
        return String(format: "%.1f", mb)
    }

    private func formattedUnitPart(mb: Double) -> String {
        mb >= 1024.0 ? "GB" : "MB"
    }

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.13)))
            .foregroundStyle(color)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func speedTestButton(title: String, region: String) -> some View {
        let isRunning = (store.runningSpeedTestRegion == region)
        return Button {
            store.runSpeedTest(region: region, for: stick.id)
        } label: {
            if isRunning {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text("测速中")
                }
            } else {
                Text(title)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .disabled(!stick.isConnected || store.runningSpeedTestRegion != nil || stick.airplaneMode || !stick.dataEnabled)
    }

    private func speedResultChip(title: String, result: HTTPSpeedTestResult, tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
            Text("\(result.latencyMs) ms")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            Text("·")
                .foregroundStyle(.tertiary)
            Text(String(format: "%.1f Mbps", result.downloadMbps))
                .font(.caption.weight(.semibold).monospacedDigit())
            if result.egressMode == "global" {
                Text("全局")
                    .font(.caption2)
                    .foregroundStyle(.purple)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(tint.opacity(0.09)))
    }
}

struct NativeCardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
            )
    }
}

struct SignalBarsView: View {
    let bars: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(1...4, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(idx <= bars ? Color.green : Color.primary.opacity(0.14))
                    .frame(width: 4, height: CGFloat(5 + idx * 4))
            }
        }
    }
}
