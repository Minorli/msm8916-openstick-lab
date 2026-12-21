import SwiftUI

enum NetworkTab: String, CaseIterable, Identifiable {
    case access = "上网方式"
    case cellular = "蜂窝"
    case wifi = "Wi-Fi"
    case home = "回家"
    case usb = "USB"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .access: return L("上网方式", "Access")
        case .cellular: return L("蜂窝", "Cellular")
        case .wifi: return "Wi-Fi"
        case .home: return L("回家", "Home")
        case .usb: return "USB"
        }
    }
}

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
    @State var showSTAPassword: Bool = false

    @State var subnetInput: String = ""
    @State var draftSubnets: [String] = []
    @State var draftRoutingMode: HomeRoutingMode = .splitHomeOnly
    @State var draftHomeDNS: String = ""
    @State var draftHomeSuffixes: String = ""
    @State var draftWGConfig: String = ""
    @State var showWGEditor: Bool = false
    @State var showUSBProtocols: Bool = false

    @State var tab: NetworkTab = .access

    var body: some View {
        VStack(spacing: 0) {
            SectionTabBar(tabs: NetworkTab.allCases, selection: $tab) { $0.title }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch tab {
                    case .access:
                        workModeSection
                        Text(L("出行场景的一键组合见「出行 → 场景预设」。", "For one-click travel combos, see Travel → Presets."))
                            .font(.caption).foregroundStyle(.secondary)
                    case .cellular:
                        cellularSection
                        RadioPolicyCard(store: store, stick: stick)
                        EUICCCard(store: store, stick: stick)
                    case .wifi:
                        wifiRadioSection
                        WebPINCard(store: store, stick: stick)
                        GatewayTrialCard(store: store, stick: stick, interface: .hotspot)
                    case .home:
                        wireGuardSection
                        homeSplitRoutingSection
                    case .usb:
                        usbProtocolSection
                        GatewayTrialCard(store: store, stick: stick, interface: .usb)
                    }
                }
                .padding(20)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncDrafts() }
        .onChange(of: stick.id) { _, _ in syncDrafts() }
        .onChange(of: stick.hotspot.ssid) { oldVal, newVal in
            if !newVal.isEmpty && (ssidDraft.isEmpty || ssidDraft == oldVal) {
                ssidDraft = newVal
            }
        }
        .onChange(of: stick.hotspot.channel) { oldVal, newVal in
            let clamped = min(11, max(1, newVal))
            if channelDraft == min(11, max(1, oldVal)) {
                channelDraft = clamped
            }
        }
        .onChange(of: stick.wifiRole) { _, newRole in
            if newRole == .clientSTA {
                wifiTab = 1
            }
        }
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
