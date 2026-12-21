import SwiftUI

/// The browser console PIN lives with the hotspot it protects.
struct WebPINCard: View {
    @Bindable var store: StickStore
    let stick: StickDevice
    @State private var pinDraft = ""

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("网页管理 PIN", "Web Console PIN"))
                    .font(.headline)
                Text(L("热点或 USB 上的浏览器需要此 PIN。当前 \(stick.webPIN.isEmpty ? "—" : stick.webPIN)", "Required for browser login over hotspot or USB. Current: \(stick.webPIN.isEmpty ? "—" : stick.webPIN)"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !stick.webPIN.isEmpty {
                Button(L("复制", "Copy")) { store.copyToClipboard(stick.webPIN, label: L("已复制 PIN", "Copied PIN")) }
                    .controlSize(.small)
            }
            TextField(L("4–16 位新 PIN", "New PIN (4–16)"), text: $pinDraft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 118)
            Button(L("更新", "Update")) {
                store.updateWebPIN(pinDraft, for: stick.id)
                pinDraft = ""
            }
            .controlSize(.small)
            .disabled(pinDraft.count < 4 || !stick.isLiveHardware)
        }
        .cardStyle()
        .onChange(of: stick.id) { _, _ in pinDraft = "" }
    }
}

/// Trial of a new USB or hotspot subnet, next to the interface it changes.
struct GatewayTrialCard: View {
    enum Interface { case usb, hotspot }
    @Bindable var store: StickStore
    let stick: StickDevice
    let interface: Interface
    @State private var gateway = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(interface == .usb ? L("USB 网段", "USB Subnet") : L("热点网段", "Hotspot Subnet"))
                .font(.headline)
            HStack {
                TextField(interface == .usb
                          ? L("USB 网关，如 10.167.9.1/24", "USB gateway, e.g. 10.167.9.1/24")
                          : L("热点网关，如 10.43.0.1/24", "Hotspot gateway, e.g. 10.43.0.1/24"), text: $gateway)
                    .textFieldStyle(.roundedBorder)
                Button(interface == .usb ? L("试用新网段", "Try Subnet") : L("试用热点网段", "Try Hotspot Subnet")) {
                    let plan = interface == .usb ? NetworkPlan(gateway: gateway) : NetworkPlan(hotspot_gateway: gateway)
                    store.startPlan(plan, id: stick.id)
                }
                .disabled(gateway.isEmpty || (interface == .hotspot && stick.wifiRole != .hotspotAP))
            }
            Text(interface == .usb
                 ? L("检查与家庭网段的冲突，90 秒内确认，否则恢复原地址。", "Checks for home subnet conflicts. Confirm within 90s or it auto-reverts.")
                 : L("通过 USB 调整已开启的热点。连接会短暂中断，请重新连接并核对新地址和证书指纹。", "Adjusts active hotspot via USB. Clients briefly disconnect; reconnect and verify the new IP & TLS fingerprint."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .disabled(!stick.isConnected || store.demoModeEnabled || store.isBusyAction || stick.trialUntil != 0)
        .onChange(of: stick.id) { _, _ in gateway = "" }
    }
}
