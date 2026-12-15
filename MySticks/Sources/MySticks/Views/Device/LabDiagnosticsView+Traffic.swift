import Charts
import SwiftUI

extension LabDiagnosticsView {
    // MARK: - 3. Daily Traffic History

    var dailyTrafficHistoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("历史流量")
                        .font(.headline)
                    Text("本月 \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB)) · 今日 \(StickDevice.formatDataAmount(mb: stick.todayUsedMB)) · 本次开机 \(StickDevice.formatDataAmount(mb: stick.sessionUsedMB))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(role: .destructive) {
                    store.resetMonthlyTraffic(for: stick.id)
                } label: {
                    Text("清零本月")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
            }

            if stick.dailyTraffic.isEmpty {
                Text("暂无按日记录，产生蜂窝流量后将自动保留近 30 天用量。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 10)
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
                .frame(height: 125)
            }
        }
        .cardStyle()
    }
}
