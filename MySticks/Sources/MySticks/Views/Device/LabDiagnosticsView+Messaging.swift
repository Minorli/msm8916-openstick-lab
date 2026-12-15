import Charts
import SwiftUI

extension LabDiagnosticsView {
    // MARK: - 6. SMS Forwarding

    var smsWebhookCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("短信转发")
                    .font(.headline)
                Spacer()
                Text("已归档 \(stick.smsArchiveCount) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Picker("类型", selection: $webhookKindDraft) {
                    Text("Bark").tag("bark")
                    Text("JSON POST").tag("json")
                }
                .labelsHidden()
                .frame(width: 108)

                SecureField("Webhook URL", text: $webhookURLDraft)
                    .textFieldStyle(.roundedBorder)

                Button("保存") {
                    store.saveWebhook(url: webhookURLDraft, kind: webhookKindDraft, filter: webhookFilterDraft, autoClean: autoCleanDraft, for: stick.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!stick.isLiveHardware)
            }

            TextField("转发过滤条件，留空转发全部", text:$webhookFilterDraft)
            Text("用逗号分隔，命中任一条件即转发。otp 仅匹配验证码，from=10010 匹配发件人，也可直接写正文关键词。").font(.caption).foregroundStyle(.secondary)
            Toggle("归档后自动清理 SIM 卡旧短信，防止容量写满", isOn: $autoCleanDraft)
                .toggleStyle(.switch)
                .font(.caption)
        }
        .cardStyle()
    }

    // MARK: - 7. eUICC

    var euiccCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    Text("eUICC / eSIM")
                        .font(.headline)
                    Text(stick.lpacInstalled ? "lpac 就绪" : "未安装 lpac")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(stick.lpacInstalled ? Color.green.opacity(0.14) : Color.secondary.opacity(0.12)))
                        .foregroundStyle(stick.lpacInstalled ? .green : .secondary)
                }
                Spacer()
                Button("检查") {
                    store.refreshEUICCInfo(for: stick.id)
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware)
            }

            Text(stick.euiccMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            if stick.lpacInstalled {
                HStack(spacing: 8) {
                    TextField("LPA:1$SM-DP+$MatchingID", text: $lpaCodeDraft)
                        .textFieldStyle(.roundedBorder)
                    SecureField(EUICCActivation.needsConfirmation(lpaCodeDraft) ? "确认码（必填）" : "确认码（如有）", text: $lpaConfirmDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 130)
                    Button("下载配置") {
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
