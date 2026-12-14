import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var store: StickStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let stick = store.selectedStick

        VStack(spacing: 12) {
            headerSection(stick)

            // Quick device switcher pills
            HStack(spacing: 6) {
                ForEach(store.sticks) { item in
                    Button {
                        store.selectStick(item.id)
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(item.isConnected ? .green : .secondary.opacity(0.45))
                                .frame(width: 6, height: 6)
                            Text(item.label)
                                .font(.caption.weight(.semibold).monospacedDigit())
                            Text(item.nickname)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .padding(.horizontal, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(item.id == stick.id ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Live throughput strip
            HStack(spacing: 10) {
                metricPill(
                    title: "下行",
                    value: stick.isConnected && !stick.airplaneMode
                        ? String(format: "%.1f Mbps", stick.currentDownloadMbps)
                        : "—",
                    symbol: "arrow.down.circle.fill",
                    tint: .blue
                )
                metricPill(
                    title: "上行",
                    value: stick.isConnected && !stick.airplaneMode
                        ? String(format: "%.1f Mbps", stick.currentUploadMbps)
                        : "—",
                    symbol: "arrow.up.circle.fill",
                    tint: .teal
                )
            }

            // Control Center style toggles (eager 2x2 grid so MenuBarExtra always materializes tiles)
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    controlTile(
                        title: "科学上网 / 回家",
                        subtitle: stick.wgEgressMode.shortLabel,
                        symbol: stick.wgEgressMode == .globalHome ? "globe.asia.australia.fill" : "lock.shield.fill",
                        isActive: stick.isConnected && stick.wgActive,
                        activeColor: stick.wgEgressMode == .globalHome ? .purple : .blue
                    ) {
                        let next: WireGuardEgressMode
                        switch stick.wgEgressMode {
                        case .off: next = .homeOnly
                        case .homeOnly: next = .globalHome
                        case .globalHome: next = .homeOnly
                        }
                        store.setWireGuardEgressMode(next, for: stick.id)
                    }

                    controlTile(
                        title: "Wi-Fi 热点",
                        subtitle: stick.hotspot.enabled ? stick.hotspot.ssid : "已关闭",
                        symbol: "personalhotspot",
                        isActive: stick.isConnected && stick.hotspot.enabled,
                        activeColor: .green
                    ) {
                        store.toggleHotspot(for: stick.id)
                    }
                }

                HStack(spacing: 8) {
                    controlTile(
                        title: "飞行模式",
                        subtitle: stick.airplaneMode ? "射频关闭" : (stick.isSIMMissing ? "未插卡" : stick.rf.networkType),
                        symbol: "airplane",
                        isActive: stick.airplaneMode,
                        activeColor: .orange
                    ) {
                        store.toggleAirplaneMode(for: stick.id)
                    }

                    controlTile(
                        title: "USB 协议",
                        subtitle: stick.usbProtocol.rawValue,
                        symbol: "cable.connector",
                        isActive: stick.usbProtocol == .cdcNCM,
                        activeColor: .indigo
                    ) {
                        let next: USBProtocolMode = stick.usbProtocol == .cdcNCM ? .rndis : .cdcNCM
                        store.setUSBProtocol(next, for: stick.id)
                    }
                }
            }

            Divider()

            // Footer controls
            HStack {
                Toggle("菜单栏网速", isOn: $store.showSpeedInMenuBar)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)

                Spacer()

                Button("打开主窗口") {
                    openMainWindow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("退出 MySticks")
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func headerSection(_ stick: StickDevice) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(stick.isConnected ? stick.accentColor.opacity(0.18) : Color.secondary.opacity(0.12))
                    .frame(width: 38, height: 38)
                Image(systemName: stick.isConnected ? "cellularbars" : "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(stick.isConnected ? stick.accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("MySticks · \(stick.label)")
                        .font(.headline.monospacedDigit())
                    if stick.totalUnreadSMS > 0 {
                        Button {
                            store.selectedSection = .messages
                            openMainWindow()
                        } label: {
                            Label("\(stick.totalUnreadSMS)", systemImage: "message.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(.blue.opacity(0.16)))
                                .foregroundStyle(.blue)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text(stick.isConnected
                     ? (stick.isSIMMissing
                        ? "ADB 实机在线 · 未插 SIM · 热点 \(stick.hotspot.enabled ? stick.hotspot.ssid : "关闭")"
                        : "\(stick.carrier) · \(stick.rf.rsrp) dBm · \(stick.usbProtocol.rawValue)")
                     : "设备未插入 · 点击主窗口查看配置或开演示模式")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private func metricPill(title: String, value: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private func controlTile(
        title: String,
        subtitle: String,
        symbol: String,
        isActive: Bool,
        activeColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(isActive ? activeColor : Color.primary.opacity(0.09))
                        .frame(width: 28, height: 28)
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isActive ? .white : .primary)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isActive ? activeColor.opacity(0.14) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(isActive ? activeColor.opacity(0.32) : Color.primary.opacity(0.06), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func openMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}
