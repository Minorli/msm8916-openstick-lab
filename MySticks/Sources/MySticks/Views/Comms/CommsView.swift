import SwiftUI

enum CommsTab: String, CaseIterable, Identifiable {
    case sms = "短信"
    case calls = "通话"
    case forwarding = "转发"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sms: return L("短信", "SMS")
        case .calls: return L("通话", "Calls")
        case .forwarding: return L("转发", "Forwarding")
        }
    }
}

/// 短信、通话与转发 share one section: all three act on the SIM's messaging.
struct CommsView: View {
    @Bindable var store: StickStore
    let stick: StickDevice
    @State private var tab: CommsTab = .sms

    var body: some View {
        VStack(spacing: 0) {
            SectionTabBar(tabs: CommsTab.allCases, selection: $tab) { tab in
                tab == .sms && stick.totalUnreadSMS > 0 ? "\(tab.title) \(stick.totalUnreadSMS)" : tab.title
            }
            switch tab {
            case .sms:
                if stick.isLiveHardware, case .notInstalled = stick.agentSyncState {
                    Label(L("短信由设备服务 stickd 读取和归档。请在「设备 → 设备服务」安装后查看。", "SMS archival is provided by stickd. Install it in Device → Agent Service."), systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                MessagesView(store: store, stick: stick)
            case .calls:
                PhoneView(store: store, stick: stick)
            case .forwarding:
                ScrollView {
                    SMSForwardingCard(store: store, stick: stick).padding(20)
                }
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
    }
}

struct SMSForwardingCard: View {
    @Bindable var store: StickStore
    let stick: StickDevice
    @State private var webhookFilterDraft = ""
    @State private var webhookURLDraft = ""
    @State private var webhookKindDraft = "bark"
    @State private var autoCleanDraft = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("短信转发", "SMS Forwarding"))
                    .font(.headline)
                Spacer()
                Text(L("已归档 \(stick.smsArchiveCount) 条", "\(stick.smsArchiveCount) archived"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Picker(L("类型", "Type"), selection: $webhookKindDraft) {
                    Text("Bark").tag("bark")
                    Text("JSON POST").tag("json")
                }
                .labelsHidden()
                .frame(width: 108)

                SecureField("Webhook URL", text: $webhookURLDraft)
                    .textFieldStyle(.roundedBorder)

                Button(L("保存", "Save")) {
                    store.saveWebhook(url: webhookURLDraft, kind: webhookKindDraft, filter: webhookFilterDraft, autoClean: autoCleanDraft, for: stick.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!stick.isLiveHardware)
            }

            TextField(L("转发过滤条件，留空转发全部", "Filter rules (leave empty to forward all)"), text:$webhookFilterDraft)
            Text(L("用逗号分隔，命中任一条件即转发。otp 仅匹配验证码，from=10010 匹配发件人，也可直接写正文关键词。",
                   "Comma-separated match rules (OR). Use otp for verification codes, from=10010 for sender, or any text keyword.")).font(.caption).foregroundStyle(.secondary)
            Toggle(L("归档后自动清理 SIM 卡旧短信，防止容量写满", "Auto-clean old SIM SMS slots after archiving"), isOn: $autoCleanDraft)
                .toggleStyle(.switch)
                .font(.caption)
        }
        .cardStyle()
        .onAppear(perform: syncDrafts)
        .onChange(of: stick.id) { _, _ in syncDrafts() }
        .onChange(of: stick.webhookURL) { _, _ in syncDrafts() }
        .onChange(of: stick.webhookFilter) { _, _ in syncDrafts() }
    }

    private func syncDrafts() {
        webhookFilterDraft = stick.webhookFilter
        webhookURLDraft = stick.webhookURL
        webhookKindDraft = stick.webhookKind.isEmpty ? "bark" : stick.webhookKind
        autoCleanDraft = stick.autoCleanSIMSlots
    }
}
