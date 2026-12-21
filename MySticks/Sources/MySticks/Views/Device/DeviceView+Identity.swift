import Charts
import SwiftUI

extension DeviceView {
    // MARK: - 1. Device & SIM Identity

    var simIdentityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("设备与 SIM", "Device & SIM"))
                    .font(.headline)
                Spacer()
                Button {
                    revealSensitiveIdentity.toggle()
                } label: {
                    Label(revealSensitiveIdentity ? L("隐藏", "Hide") : L("显示完整号码", "Reveal IDs"), systemImage: revealSensitiveIdentity ? "eye.slash" : "eye")
                }
                .controlSize(.small)
            }

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 10
            ) {
                identityCell(L("本机号码", "Phone Number"), raw: stick.ownNumber, subtitle: stick.simOperatorName.isEmpty ? stick.carrier : stick.simOperatorName, keepPrefix: 5, keepSuffix: 3)
                identityCell("IMEI", raw: stick.imei, subtitle: stick.modemRevision, keepPrefix: 6, keepSuffix: 3)
                identityCell("ICCID", raw: stick.iccid, subtitle: stick.activeSIMSlot == 1 ? L("外置卡槽", "External Slot") : L("板载贴片卡", "Onboard SIM"), keepPrefix: 6, keepSuffix: 4)
                identityCell("IMSI", raw: stick.imsi, subtitle: stick.operatorCode.isEmpty ? L("运营商识别码", "Operator Code") : "PLMN \(stick.operatorCode)", keepPrefix: 5, keepSuffix: 3)
                identityCell(L("蜂窝 IP", "Cellular IP"), raw: stick.ipAddress, subtitle: "APN \(stick.apn)", keepPrefix: 7, keepSuffix: 3)
                identityCell(L("硬件标识", "Hardware ID"), raw: stick.boardID, subtitle: stick.adbSerial ?? "—", keepPrefix: 4, keepSuffix: 4)
            }
        }
        .cardStyle()
    }

    func identityCell(_ title: String, raw: String, subtitle: String, keepPrefix: Int, keepSuffix: Int) -> some View {
        let hasValue = !raw.isEmpty && raw != "—" && raw != "--"
        let display = hasValue ? (revealSensitiveIdentity ? raw : StickDevice.maskSensitive(raw, keepPrefix: keepPrefix, keepSuffix: keepSuffix)) : "—"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if hasValue {
                    Button {
                        store.copyToClipboard(raw, label: L("已复制 \(title)", "Copied \(title)"))
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("复制 \(title)", "Copy \(title)"))
                }
            }
            Text(display)
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .textSelection(.enabled)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
    }

    // MARK: - 2. RF & Cell Telemetry

    var rfDetailCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("蜂窝信号与基站", "Cellular RF & Cell Info"))
                    .font(.headline)
                Spacer()
                Button(L("复制摘要", "Copy Summary")) {
                    let summary = """
                    \(stick.label) (\(stick.nickname))
                    OS: \(stick.firmwareVersion) | Kernel: \(stick.kernelVersion)
                    Modem: \(stick.modemRevision) | State: \(stick.modemState) (\(stick.registrationState))
                    Band: \(stick.rf.band) (EARFCN \(stick.earfcn)) | RSRP \(stick.rf.rsrp) dBm / RSRQ \(stick.rf.rsrq) dB / SINR \(String(format: "%.1f", stick.rf.sinr)) dB
                    Cell: PCI \(stick.rf.pci) | CID \(stick.rf.cellID) | TAC \(stick.tac)
                    USB: \(stick.activeUSBFunctions.joined(separator: ", "))
                    """
                    store.copyToClipboard(summary, label: L("已复制摘要", "Summary copied"))
                }
                .controlSize(.small)
            }

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 10
            ) {
                metricCell(L("驻留频段", "Active Band"), stick.isSIMMissing ? L("无卡", "No SIM") : stick.rf.band, stick.earfcn > 0 ? "EARFCN \(stick.earfcn)" : stick.supportedBands.joined(separator: "/"))
                metricCell("RSRP / RSRQ", stick.isSIMMissing ? L("无卡", "No SIM") : "\(stick.rf.rsrp) dBm / \(stick.rf.rsrq) dB", "SINR \(String(format: "%.1f", stick.rf.sinr)) dB · \(stick.rf.qualityLabel)")
                metricCell(L("小区信息", "Serving Cell"), stick.isSIMMissing ? "—" : "PCI \(stick.rf.pci) · \(stick.rf.cellID)", stick.tac.isEmpty ? stick.modemState : "TAC \(stick.tac)")
                metricCell(L("网络注册", "Registration"), stick.registrationLabel, stick.operatorCode.isEmpty ? stick.carrier : "\(stick.carrier) · \(stick.operatorCode)")
                metricCell(L("供电与 USB", "Power & USB"), stick.powerSourceLabel, stick.activeUSBFunctions.isEmpty ? stick.usbProtocol.displayName : stick.activeUSBFunctions.joined(separator: " + "))
                metricCell(L("系统资源", "System Resources"), "\(stick.memoryUsedMB) / \(stick.memoryTotalMB) MB", L("存储 \(stick.diskSummary)", "Disk \(stick.diskSummary)"))
            }
        }
        .cardStyle()
    }
}
