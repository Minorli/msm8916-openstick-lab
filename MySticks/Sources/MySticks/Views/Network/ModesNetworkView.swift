import SwiftUI

struct ModesNetworkView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    @State var apnDraft: String = ""
    @State var ssidDraft: String = ""
    @State var passwordDraft: String = ""
    @State var channelDraft: Int = 6
    @State var showPassword: Bool = false

    @State var wifiTab: Int = 0
    @State var connectingSSID: String?
    @State var staPasswordDraft: String = ""

    @State var subnetInput: String = ""
    @State var draftSubnets: [String] = []
    @State var draftRoutingMode: HomeRoutingMode = .splitHomeOnly
    @State var draftHomeDNS: String = ""
    @State var draftHomeSuffixes: String = ""
    @State var draftWGConfig: String = ""
    @State var showWGEditor: Bool = false
    @State var showUSBProtocols: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                workModeSection
                wireGuardSection
                homeSplitRoutingSection
                cellularSection
                wifiRadioSection
                usbProtocolSection
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncDrafts() }
        .onChange(of: stick.id) { _, _ in syncDrafts() }
        .onChange(of: store.macWiFiOnline) { _, wifiOnline in
            if !wifiOnline && !store.demoModeEnabled {
                draftRoutingMode = .full4GAndHome
            }
        }
        .onChange(of: stick.homeSubnets) { _, newVal in
            if draftSubnets.isEmpty && !newVal.isEmpty {
                draftSubnets = newVal
            }
        }
        .onChange(of: stick.wgConfigPreview) { _, newVal in
            if !showWGEditor && !newVal.isEmpty {
                draftWGConfig = newVal
            }
        }
    }

    func syncDrafts() {
        apnDraft = (stick.apn == "未配置" || stick.apn == "自动") ? "" : stick.apn
        ssidDraft = stick.hotspot.ssid
        passwordDraft = stick.hotspot.password
        channelDraft = min(11, max(1, stick.hotspot.channel))
        draftSubnets = stick.homeSubnets
        draftRoutingMode = (!store.macWiFiOnline && !store.demoModeEnabled) ? .full4GAndHome : stick.homeRoutingMode
        draftHomeDNS = stick.homeDNSServer
        draftHomeSuffixes = stick.homeDNSSuffixes.joined(separator: ", ")
        draftWGConfig = stick.wgConfigPreview
        wifiTab = (stick.wifiRole == .clientSTA) ? 1 : 0
    }
}
