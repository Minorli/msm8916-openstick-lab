import Charts
import SwiftUI

struct OverviewView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if stick.isLiveHardware && stick.agentSyncState.needsAction {
                    agentSyncBanner
                }

                heroCard

                // Quick KPI row
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 12
                ) {
                    kpiCard(
                        title: "实时下行",
                        value: stick.isConnected && !stick.airplaneMode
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
                            ? "支持 \(stick.supportedBands.joined(separator: "/"))"
                            : "\(stick.rf.band) · SINR \(String(format: "%.1f", stick.rf.sinr)) dB",
                        symbol: "cellularbars",
                        tint: stick.isSIMMissing ? .orange : .green
                    )
                    kpiCard(
                        title: "系统内存",
                        value: stick.isConnected ? "\(stick.memoryUsedMB)" : "—",
                        unit: "/ \(stick.memoryTotalMB) MB",
                        footnote: "存储 \(stick.diskSummary)",
                        symbol: "memorychip",
                        tint: .indigo
                    )
                    kpiCard(
                        title: "CPU 与运行",
                        value: stick.isConnected && stick.cpuMHz > 0 ? "\(stick.cpuMHz)" : "—",
                        unit: "MHz",
                        footnote: stick.uptimeSeconds > 0
                            ? "已运行 \(stick.uptimeSeconds / 60) 分钟"
                            : "基带 \(stick.modemRevision)",
                        symbol: "cpu",
                        tint: .teal
                    )
                }

                // Live Throughput Chart
                throughputChartCard

                // Bottom row: Monthly quota + Quick controls
                HStack(alignment: .top, spacing: 14) {
                    quotaCard
                    quickActionsCard
                }
            }
            .padding(22)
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
                Text("原子部署到 /opt/mysticks，含 SHA-256 校验、自检与 /healthz 失败自动回滚。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("一键部署 / 升级") {
                store.deployOrUpgradeAgent(for: stick.id)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.isBusyAction)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.blue.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.blue.opacity(0.25), lineWidth: 0.75))
    }

    private var heroCard: some View {
        HStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: stick.isConnected
                                ? [stick.accentColor.opacity(0.24), stick.accentColor.opacity(0.08)]
                                : [Color.secondary.opacity(0.14), Color.secondary.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 68, height: 68)
                Image(systemName: stick.isConnected ? "antenna.radiowaves.left.and.right" : "cable.connector.slash")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(stick.isConnected ? stick.accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text("\(stick.label) · \(stick.nickname)")
                        .font(.title2.weight(.semibold))

                    statusBadge(
                        text: stick.isConnected
                            ? (stick.airplaneMode ? "飞行模式" : (stick.isSIMMissing ? "ADB 实机 · 未插卡" : "LTE 在线"))
                            : "未连接",
                        color: stick.isConnected ? (stick.airplaneMode || stick.isSIMMissing ? .orange : .green) : .secondary
                    )

                    statusBadge(text: stick.usbProtocol.rawValue, color: .blue)
                }

                Text("基带 \(stick.modemRevision) · USB \(stick.managementIP) · Wi-Fi \(stick.wifiIP) · 蜂窝 \(stick.ipAddress)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text("\(stick.firmwareVersion)  |  \(stick.kernelVersion)")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 8) {
                SignalBarsView(bars: stick.isConnected && !stick.airplaneMode ? stick.rf.signalBars : 0)
                Text(stick.workMode.rawValue)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var throughputChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("实时蜂窝吞吐量")
                        .font(.headline)
                    Text(store.demoModeEnabled ? "近 1 分钟上下行速率（演示模拟数据）" : "近 1 分钟实时上下行速率")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 14) {
                    legendDot(color: .blue, label: "下行")
                    legendDot(color: .teal, label: "上行")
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
                            colors: [.blue.opacity(0.24), .blue.opacity(0.01)],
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
                    .lineStyle(StrokeStyle(lineWidth: 2.2))
                    .interpolationMethod(.catmullRom)

                    LineMark(
                        x: .value("时间", sample.timestamp),
                        y: .value("上行", sample.uploadMbps),
                        series: .value("方向", "上行")
                    )
                    .foregroundStyle(.teal)
                    .lineStyle(StrokeStyle(lineWidth: 1.8, dash: [4, 3]))
                    .interpolationMethod(.catmullRom)
                }
            }
            .chartYAxisLabel("Mbps")
            .chartXAxis(.hidden)
            .frame(height: 175)
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var quotaCard: some View {
        let ratio = min(1.0, stick.monthlyUsedGB / max(1.0, stick.monthlyLimitGB))

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("蜂窝流量统计（QMI 硬件计数）")
                    .font(.headline)
                Spacer()
                Menu {
                    ForEach([20.0, 40.0, 60.0, 100.0, 200.0], id: \.self) { gb in
                        Button("月套餐 \(Int(gb)) GB") {
                            store.setMonthlyQuota(gb, for: stick.id)
                        }
                    }
                    Divider()
                    Button("清零本月统计", role: .destructive) {
                        store.resetMonthlyTraffic(for: stick.id)
                    }
                } label: {
                    Text(String(format: "%.1f%%", ratio * 100))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("设置月套餐配额或清零统计")
            }

            ProgressView(value: ratio)
                .tint(ratio > 0.85 ? .orange : .blue)

            HStack {
                Text("本月 \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB))")
                    .font(.subheadline.weight(.medium).monospacedDigit())
                Spacer()
                Text("今日 \(StickDevice.formatDataAmount(mb: stick.todayUsedMB)) · 套餐 \(Int(stick.monthlyLimitGB)) GB")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Divider()

            HStack(spacing: 12) {
                Label("本次开机 \(StickDevice.formatDataAmount(mb: stick.sessionUsedMB))", systemImage: "arrow.up.arrow.down")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Label(stick.ownNumber.isEmpty ? "SIM \(stick.activeSIMSlot == 1 ? "外置槽" : "贴片卡")" : StickDevice.maskSensitive(stick.ownNumber, keepPrefix: 5, keepSuffix: 3), systemImage: "simcard.fill")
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

            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Label("棒子出口", systemImage: stick.wgEgressMode == .globalHome ? "globe.asia.australia.fill" : "lock.shield.fill")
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
                    Label("开启 Wi-Fi 热点（\(stick.hotspot.ssid)）", systemImage: "personalhotspot")
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { stick.hotspot.enabled },
                        set: { _ in store.toggleHotspot(for: stick.id) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                HStack(spacing: 8) {
                    Label("飞行模式（断开蜂窝射频）", systemImage: "airplane")
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { stick.airplaneMode },
                        set: { _ in store.toggleAirplaneMode(for: stick.id) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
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
        VStack(alignment: .leading, spacing: 8) {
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
                    .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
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

    private func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.14)))
            .foregroundStyle(color)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct NativeCardBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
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
                    .fill(idx <= bars ? Color.green : Color.primary.opacity(0.15))
                    .frame(width: 4, height: CGFloat(5 + idx * 4))
            }
        }
    }
}
