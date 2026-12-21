import SwiftUI

extension ModesNetworkView {
    // MARK: - 6. USB Protocol (Collapsible)

    var usbProtocolSection: some View {
        DisclosureGroup(isExpanded: $showUSBProtocols) {
            VStack(spacing: 8) {
                ForEach(USBProtocolMode.allCases.filter { $0 != .adbOnly }) { proto in
                    let selected = stick.usbProtocol == proto
                    Button {
                        store.setUSBProtocol(proto, for: stick.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected ? .blue : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(proto.displayName)
                                        .font(.subheadline.weight(.medium))
                                    Text(proto.badge)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(proto == .cdcNCM ? Color.green.opacity(0.14) : Color.secondary.opacity(0.1)))
                                        .foregroundStyle(proto == .cdcNCM ? .green : .secondary)
                                }
                                Text(proto.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.025)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 10)
        } label: {
            HStack {
                Text(L("USB 网卡协议", "USB Ethernet Protocol"))
                    .font(.headline)
                Spacer()
                Text(stick.usbProtocol.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }
}
