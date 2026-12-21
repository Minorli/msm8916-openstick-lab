import SwiftUI

extension ModesNetworkView {
    // MARK: - 1. Work Mode

    var workModeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("工作方式", "Work Mode"))
                    .font(.headline)
                Spacer()
                Text(stick.usbProtocol.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                ForEach(StickWorkMode.allCases) { mode in
                    workModeButton(mode)
                }
            }
        }
        .cardStyle()
    }

    func workModeButton(_ mode: StickWorkMode) -> some View {
        let selected = stick.workMode == mode
        let fill: Color = selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.03)
        let stroke: Color = selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07)

        return Button {
            store.setWorkMode(mode, for: stick.id)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: mode.symbol)
                        .font(.title3)
                        .foregroundStyle(selected ? .blue : .secondary)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? .blue : .secondary.opacity(0.35))
                }
                Text(mode.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(mode.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: 102, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(stroke, lineWidth: selected ? 1.25 : 0.75))
        }
        .buttonStyle(.plain)
        .disabled(store.isBusyAction)
    }
}
