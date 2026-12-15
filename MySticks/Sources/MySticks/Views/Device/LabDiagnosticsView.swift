import Charts
import SwiftUI

struct LabDiagnosticsView: View {
    @State var confirmUninstall = false
    @Bindable var store: StickStore
    let stick: StickDevice

    @State var pinDraft: String = ""
    @State var webhookFilterDraft = ""
    @State var webhookURLDraft: String = ""
    @State var webhookKindDraft: String = "bark"
    @State var autoCleanDraft: Bool = false
    @State var lpaCodeDraft: String = ""
    @State var lpaConfirmDraft: String = ""
    @State var revealSensitiveIdentity: Bool = false
    @State var selectedBands: Set<String> = []
    @State var lock4GOnly: Bool = false
    @State var confirmReboot: Bool = false
    @State var showServiceSection: Bool = false
    @State var showDiagnosticsSection: Bool = false
    @State var showAdvancedTools: Bool = false
    @State var showEventLog: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                simIdentityCard
                rfDetailCard
                dailyTrafficHistoryCard
                radioAndHardwareCard
                maintenanceCard
                smsWebhookCard
                euiccCard
                serviceManagementCard
                liveProbeCard
                advancedToolsCard
                eventLogCard
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncDrafts() }
        .onChange(of: stick.id) { _, _ in syncDrafts() }
        .onChange(of: stick.webhookURL) { _, _ in syncDrafts() }
        .onChange(of: stick.webhookFilter) { _, _ in syncDrafts() }
    }

    func metricCell(_ title: String, _ value: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
    }

    func syncDrafts() {
        webhookFilterDraft = stick.webhookFilter
        webhookURLDraft = stick.webhookURL
        webhookKindDraft = stick.webhookKind.isEmpty ? "bark" : stick.webhookKind
        autoCleanDraft = stick.autoCleanSIMSlots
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
