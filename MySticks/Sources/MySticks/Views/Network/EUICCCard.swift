import SwiftUI

struct EUICCCard: View {
    @Bindable var store: StickStore
    let stick: StickDevice
    @State private var lpaCodeDraft = ""
    @State private var lpaConfirmDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    Text("eUICC / eSIM")
                        .font(.headline)
                    Text(stick.lpacInstalled ? L("lpac 就绪", "lpac Ready") : L("未安装 lpac", "lpac Missing"))
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(stick.lpacInstalled ? Color.green.opacity(0.14) : Color.secondary.opacity(0.12)))
                        .foregroundStyle(stick.lpacInstalled ? .green : .secondary)
                }
                Spacer()
                Button(L("检查", "Check")) {
                    store.refreshEUICCInfo(for: stick.id)
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware)
            }

            Text(L10n.translateDynamic(stick.euiccMessage))
                .font(.caption)
                .foregroundStyle(.secondary)

            if stick.lpacInstalled {
                HStack(spacing: 8) {
                    TextField("LPA:1$SM-DP+$MatchingID", text: $lpaCodeDraft)
                        .textFieldStyle(.roundedBorder)
                    SecureField(EUICCActivation.needsConfirmation(lpaCodeDraft) ? L("确认码（必填）", "Confirmation Code (Required)") : L("确认码（如有）", "Confirmation Code (Optional)"), text: $lpaConfirmDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 130)
                    Button(L("下载配置", "Download Profile")) {
                        store.downloadEUICCProfile(activationCode: lpaCodeDraft, confirmationCode: lpaConfirmDraft, for: stick.id)
                        lpaConfirmDraft = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!lpaCodeDraft.hasPrefix("LPA:1$") || (EUICCActivation.needsConfirmation(lpaCodeDraft) && lpaConfirmDraft.isEmpty))
                }
            }
        }
        .cardStyle()
    }
}
