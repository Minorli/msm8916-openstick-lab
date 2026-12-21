import SwiftUI

/// LTE band and 2G/3G fallback policy, moved from the device page to 网络 → 蜂窝.
struct RadioPolicyCard: View {
    @Bindable var store: StickStore
    let stick: StickDevice
    @State private var selectedBands: Set<String> = []
    @State private var lock4GOnly = false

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

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("频段与制式", "LTE Bands & Radio Mode"))
                    .font(.headline)
                Spacer()
                if !stick.allowedMode.isEmpty {
                    Text(stick.allowedMode)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Toggle(L("仅使用 4G（不回落 3G / 2G）", "4G LTE Only (No 3G/2G Fallback)"), isOn: $lock4GOnly)
                    .toggleStyle(.switch)
                    .font(.subheadline)

                HStack(spacing: 8) {
                    Text(L("LTE 频段", "LTE Bands"))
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
                    Button(L("自动（全频段）", "Auto (All Bands)")) {
                        selectedBands = Set(availableBandTokens)
                        lock4GOnly = false
                        store.applyRadioPolicy(allowedMode: "2g|3g|4g", bands: ["any"], for: stick.id)
                    }
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || store.isBusyAction)

                    Button(L("应用", "Apply")) {
                        let mode = lock4GOnly ? "4g" : "2g|3g|4g"
                        store.applyRadioPolicy(allowedMode: mode, bands: Array(selectedBands).sorted(), for: stick.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || selectedBands.isEmpty || store.isBusyAction)
                }

                if isBandRestricted || lock4GOnly {
                    Label(L("锁纯 4G 会禁用 3G/2G 语音回落（可能影响来电接通），跨省或境外出行建议恢复「自动（全频段）」。", "4G-only disables 3G/2G CSFB voice fallback (calls may fail). Restore Auto before traveling."), systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
        }
        .cardStyle()
        .onAppear(perform: syncDrafts)
        .onChange(of: stick.id) { _, _ in syncDrafts() }
    }

    private func syncDrafts() {
        if !stick.currentBands.isEmpty {
            let lte = stick.currentBands.filter { $0.hasPrefix("eutran-") }
            if !lte.isEmpty { selectedBands = Set(lte) }
        }
        if selectedBands.isEmpty {
            selectedBands = Set(availableBandTokens)
        }
        if !stick.allowedMode.isEmpty {
            lock4GOnly = (stick.allowedMode.contains("allowed: 4g;") && !stick.allowedMode.contains("3g"))
        }
    }
}
