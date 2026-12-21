import SwiftUI

extension ModesNetworkView {
    // MARK: - 4. Cellular, Roaming & SIM

    var cellularSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("蜂窝网络与漫游", "Cellular & Roaming"))
                    .font(.headline)
                Spacer()
                HStack(spacing: 6) {
                    if !stick.operatorCode.isEmpty {
                        Text(stick.operatorCode)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Text(stick.registrationLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(stick.isRoaming ? .orange : .secondary)
                }
            }

            HStack(spacing: 16) {
                Toggle(L("蜂窝数据", "Cellular Data"), isOn: Binding(
                    get: { stick.dataAllowed },
                    set: { _ in store.toggleCellularData(for: stick.id) }
                ))
                .toggleStyle(.switch)
                .disabled(!stick.isConnected || stick.airplaneMode || stick.isSIMMissing)

                Divider().frame(height: 18)

                Toggle(L("数据漫游", "Data Roaming"), isOn: Binding(
                    get: { stick.dataRoaming },
                    set: { _ in store.toggleDataRoaming(for: stick.id) }
                ))
                .toggleStyle(.switch)
                .disabled(!stick.isConnected)

                Spacer()
            }
            .padding(11)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

            Text(L("关闭蜂窝数据后仍可正常接收短信和来电；出差或境外漫游时请确认数据漫游开关状态。", "SMS and incoming calls still work with cellular data off. Check Data Roaming before traveling abroad."))
                .font(.caption)
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text(L("SIM 卡槽", "SIM Slot"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .trailing)
                    Picker("", selection: Binding(
                        get: { stick.activeSIMSlot },
                        set: { store.switchSIMSlot($0, for: stick.id) }
                    )) {
                        Text(L("外置卡槽", "External Slot")).tag(1)
                        Text(L("板载贴片卡", "Onboard eSIM")).tag(2)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 240)
                    .disabled(!stick.supportsDualSIMSwitch)
                }

                GridRow {
                    Text("APN")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .trailing)
                    HStack(spacing: 8) {
                        TextField(L("留空自动识别", "Auto if empty"), text: $apnDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 180)
                        Button(L("保存", "Save")) {
                            store.applyAPN(for: stick.id, apn: apnDraft)
                        }
                        .controlSize(.small)

                        Divider().frame(height: 15)

                        Button(L("自动", "Auto")) {
                            apnDraft = ""
                            store.applyAPN(for: stick.id, apn: "")
                        }
                        .controlSize(.small)
                        Button("3gnet") {
                            apnDraft = "3gnet"
                            store.applyAPN(for: stick.id, apn: "3gnet")
                        }
                        .controlSize(.small)
                        Button("cmnet") {
                            apnDraft = "cmnet"
                            store.applyAPN(for: stick.id, apn: "cmnet")
                        }
                        .controlSize(.small)
                        Button("ctnet") {
                            apnDraft = "ctnet"
                            store.applyAPN(for: stick.id, apn: "ctnet")
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .cardStyle()
    }
}
