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
                        title: L("实时下行", "Download"),
                        value: stick.isConnected && !stick.airplaneMode && stick.dataEnabled
                            ? String(format: "%.2f", stick.currentDownloadMbps)
                            : "—",
                        unit: "Mbps",
                        footnote: L("上行 \(String(format: "%.2f", stick.currentUploadMbps)) Mbps", "Up \(String(format: "%.2f", stick.currentUploadMbps)) Mbps"),
                        symbol: "arrow.down.circle.fill",
                        tint: .blue
                    )
                    kpiCard(
                        title: L("蜂窝信号", "Cellular Signal"),
                        value: stick.isConnected
                            ? (stick.isBasebandBooting ? L("初始化", "Booting") : (stick.isSIMMissing ? L("无卡", "No SIM") : "\(stick.rf.rsrp)"))
                            : "—",
                        unit: (stick.isBasebandBooting || stick.isSIMMissing) ? "" : "dBm",
                        footnote: stick.isBasebandBooting
                            ? L("冷启动基带自愈中，请稍候…", "Initializing baseband after cold boot…")
                            : (stick.isSIMMissing
                                ? stick.supportedBands.joined(separator: " / ")
                                : "\(stick.rf.band) · SINR \(String(format: "%.1f", stick.rf.sinr))"),
                        symbol: "cellularbars",
                        tint: stick.isBasebandBooting ? .blue : (stick.isSIMMissing ? .orange : .green)
                    )
                    kpiCard(
                        title: L("今日流量", "Today"),
                        value: stick.isConnected ? formattedNumberPart(mb: stick.todayUsedMB) : "—",
                        unit: stick.isConnected ? formattedUnitPart(mb: stick.todayUsedMB) : "",
                        footnote: L("本月 \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB))", "Month \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB))"),
                        symbol: "arrow.up.arrow.down.circle.fill",
                        tint: .indigo
                    )
                    kpiCard(
                        title: L("系统状态", "System"),
                        value: stick.isConnected ? "\(stick.memoryUsedMB)" : "—",
                        unit: "/ \(stick.memoryTotalMB) MB",
                        footnote: {
                            var parts: [String] = []
                            if stick.isConnected && stick.temperatureC > 0 {
                                parts.append(String(format: "%.0f °C", stick.temperatureC))
                            }
                            if stick.uptimeSeconds > 0 {
                                parts.append(L("已运行 \(stick.formattedUptime)", "Up \(stick.formattedUptime)"))
                            } else if !stick.diskSummary.isEmpty {
                                parts.append(stick.diskSummary)
                            }
                            return parts.isEmpty ? "—" : parts.joined(separator: " · ")
                        }(),
                        symbol: stick.temperatureC >= 75 ? "thermometer.high" : "memorychip",
                        tint: stick.temperatureC >= 75 ? .orange : .teal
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

    func kpiCard(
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

    func formattedNumberPart(mb: Double) -> String {
        if mb < 0.1 { return "0" }
        if mb >= 1024.0 { return String(format: "%.2f", mb / 1024.0) }
        return String(format: "%.1f", mb)
    }

    func formattedUnitPart(mb: Double) -> String {
        mb >= 1024.0 ? "GB" : "MB"
    }

    func statusBadge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(color.opacity(0.13)))
            .foregroundStyle(color)
    }

    func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }

    func speedTestButton(title: String, region: String) -> some View {
        let isRunning = (store.runningSpeedTestRegion == region)
        return Button {
            store.runSpeedTest(region: region, for: stick.id)
        } label: {
            if isRunning {
                HStack(spacing: 4) {
                    ProgressView().controlSize(.mini)
                    Text(L("测速中", "Testing"))
                }
            } else {
                Text(title)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .disabled(!stick.isConnected || store.runningSpeedTestRegion != nil || stick.airplaneMode || !stick.dataEnabled)
    }

    func speedResultChip(title: String, result: HTTPSpeedTestResult, tint: Color) -> some View {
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
                Text(L("全局", "Global"))
                    .font(.caption2)
                    .foregroundStyle(.purple)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(tint.opacity(0.09)))
    }
}
