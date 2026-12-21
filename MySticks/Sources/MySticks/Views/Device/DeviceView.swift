import Charts
import SwiftUI

struct DeviceView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    @State var revealSensitiveIdentity: Bool = false
    @State var showServiceSection: Bool = false
    @State var showDiagnosticsSection: Bool = false
    @State var showHardwareLab: Bool = false
    @State var showAdvancedTools: Bool = false
    @State var showEventLog: Bool = false
    @State var hidTypeDraft: String = ""
    @State var hidTypeEnter: Bool = true
    @State var driveSizeDraft: Int = 512
    @State var smsCmdEnabledDraft: Bool = false
    @State var smsCmdWhitelistDraft: String = ""
    @State var smsCmdPrefixDraft: String = "#"
    @State var smsCmdLoadedStickID: String = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                simIdentityCard
                rfDetailCard
                securityCard
                maintenanceCard
                serviceManagementCard
                dangerZoneCard
                Text(L("开发者工具", "Developer & Hardware Lab"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                liveProbeCard
                hardwareLabCard
                advancedToolsCard
                eventLogCard
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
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
}
