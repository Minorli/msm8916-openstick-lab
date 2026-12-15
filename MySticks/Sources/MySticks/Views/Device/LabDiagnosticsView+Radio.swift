import Charts
import SwiftUI

extension LabDiagnosticsView {
    var availableBandTokens: [String] {
        let mapped = stick.supportedBands.compactMap { raw -> String? in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if cleaned.hasPrefix("B") {
                return "eutran-" + cleaned.dropFirst()
            }
            if cleaned.lowercased().hasPrefix("eutran-") {
                return cleaned.lowercased()
            }
            return nil
        }
        let unique = Array(Set(mapped)).sorted { a, b in
            let na = Int(a.replacingOccurrences(of: "eutran-", with: "")) ?? 999
            let nb = Int(b.replacingOccurrences(of: "eutran-", with: "")) ?? 999
            return na < nb
        }
        return unique.isEmpty ? ["eutran-1", "eutran-3", "eutran-5"] : unique
    }

    var isBandRestricted: Bool {
        !selectedBands.isEmpty && selectedBands.count < availableBandTokens.count
    }

    // MARK: - 4. RF & Hardware Controls

    var radioAndHardwareCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("射频与硬件")
                    .font(.headline)
                Spacer()
                if !stick.allowedMode.isEmpty {
                    Text(stick.allowedMode)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Toggle("仅使用 4G（不回落 3G / 2G）", isOn: $lock4GOnly)
                    .toggleStyle(.switch)
                    .font(.subheadline)

                HStack(spacing: 8) {
                    Text("LTE 频段")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(availableBandTokens, id: \.self) { band in
                        let label = band.replacingOccurrences(of: "eutran-", with: "B")
                        let isOn = selectedBands.contains(band)
                        Button {
                            if isOn && selectedBands.count > 1 {
                                selectedBands.remove(band)
                            } else {
                                selectedBands.insert(band)
                            }
                        } label: {
                            Text(label)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(isOn ? Color.blue.opacity(0.16) : Color.primary.opacity(0.05)))
                                .foregroundStyle(isOn ? .blue : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Button("自动（全频段）") {
                        selectedBands = Set(availableBandTokens)
                        lock4GOnly = false
                        store.applyRadioPolicy(allowedMode: "2g|3g|4g", bands: ["any"], for: stick.id)
                    }
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || store.isBusyAction)

                    Button("应用") {
                        let mode = lock4GOnly ? "4g" : "2g|3g|4g"
                        store.applyRadioPolicy(allowedMode: mode, bands: Array(selectedBands).sorted(), for: stick.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || selectedBands.isEmpty || store.isBusyAction)
                }

                if isBandRestricted || lock4GOnly {
                    Label("锁纯 4G 会禁用 3G/2G 语音回落（可能影响来电接通），跨省或境外出行建议恢复「自动（全频段）」。", systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

            Toggle(isOn: Binding(
                get: { stick.ledsMuted },
                set: { _ in store.toggleLEDsMuted(for: stick.id) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("夜间熄灯")
                        .font(.subheadline)
                    Text("关闭机身指示灯；关闭此选项后恢复出厂闪烁状态。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(!stick.isLiveHardware)

            Divider()

            HStack(spacing: 10) {
                Button {
                    store.softResetModem(for: stick.id)
                } label: {
                    Label("重置基带", systemImage: "antenna.radiowaves.left.and.right.circle")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)

                Button(role: .destructive) {
                    confirmReboot = true
                } label: {
                    Label("重启设备", systemImage: "restart.circle")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
                .confirmationDialog("重启 \(stick.label)？", isPresented: $confirmReboot) {
                    Button("重启", role: .destructive) {
                        store.rebootStick(for: stick.id)
                    }
                    Button("取消", role: .cancel) {}
                }

                Spacer()
                Text("重启前会自动保存当前流量统计。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .cardStyle()
    }
}
