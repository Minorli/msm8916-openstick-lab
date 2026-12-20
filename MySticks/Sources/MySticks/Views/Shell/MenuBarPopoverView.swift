import AppKit
import SwiftUI

struct MenuBarPopoverView: View {
    @Bindable var store: StickStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let stick = store.selectedStick

        VStack(spacing: 12) {
            headerSection(stick)
            if stick.isConnected { Text(stick.paths.caption).font(.caption).foregroundStyle(.secondary) }
            NetworkTrialBar(store:store)

            // Quick device switcher pills (shown only when multiple sticks are registered)
            if store.sticks.count > 1 {
                HStack(spacing: 6) {
                    ForEach(store.sticks) { item in
                        Button {
                            store.selectStick(item.id)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(item.isConnected ? .green : .secondary.opacity(0.4))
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
                                    .fill(item.id == stick.id ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.045))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Live throughput strip
            HStack(spacing: 8) {
                metricPill(
                    title: "下行",
                    value: stick.isConnected && !stick.airplaneMode && stick.dataEnabled
                        ? String(format: "%.1f Mbps", stick.currentDownloadMbps)
                        : "—",
                    symbol: "arrow.down.circle.fill",
                    tint: .blue
                )
                metricPill(
                    title: "上行",
                    value: stick.isConnected && !stick.airplaneMode && stick.dataEnabled
                        ? String(format: "%.1f Mbps", stick.currentUploadMbps)
                        : "—",
                    symbol: "arrow.up.circle.fill",
                    tint: .teal
                )
            }

            // Control Center tiles
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    controlTile(
                        title: "隧道出口",
                        subtitle: stick.wgEgressMode.shortLabel,
                        symbol: stick.wgEgressMode == .globalHome ? "globe" : "lock.shield.fill",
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
                        title: "蜂窝数据",
                        subtitle: stick.dataAllowed ? (stick.dataEnabled ? (stick.isRoaming ? "漫游中" : stick.rf.networkType) : "等待连接") : "已关闭",
                        symbol: "antenna.radiowaves.left.and.right",
                        isActive: stick.isConnected && stick.dataEnabled && !stick.airplaneMode,
                        activeColor: .blue
                    ) {
                        store.toggleCellularData(for: stick.id)
                    }

                    controlTile(
                        title: "飞行模式",
                        subtitle: stick.airplaneMode ? "已开启" : "已关闭",
                        symbol: "airplane",
                        isActive: stick.airplaneMode,
                        activeColor: .orange
                    ) {
                        store.toggleAirplaneMode(for: stick.id)
                    }
                }
            }

            Divider()

            HStack {
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("设置")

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
        .frame(width: 316)
        .onAppear { store.setMenuBarPopoverVisible(true) }
        .onDisappear { store.setMenuBarPopoverVisible(false) }
    }

    private func headerSection(_ stick: StickDevice) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(stick.isConnected ? stick.accentColor.opacity(0.16) : Color.secondary.opacity(0.1))
                    .frame(width: 36, height: 36)
                Image(systemName: stick.isConnected ? "cellularbars" : "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(stick.isConnected ? stick.accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(stick.label) · \(stick.nickname)")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    if stick.totalUnreadSMS > 0 {
                        Button {
                            store.selectedSection = .comms
                            openMainWindow()
                        } label: {
                            Label("\(stick.totalUnreadSMS)", systemImage: "message.fill")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(.blue.opacity(0.15)))
                                .foregroundStyle(.blue)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Text(headerSubtitle(stick))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
    }

    private func headerSubtitle(_ stick: StickDevice) -> String {
        if !stick.isConnected { return "未连接设备" }
        if stick.isBasebandBooting { return "基带初始化中…" }
        if stick.isSIMMissing { return "未插 SIM 卡 · \(stick.workMode.rawValue)" }
        let roam = stick.isRoaming ? " · 漫游" : ""
        return "\(stick.carrier)\(roam) · \(stick.rf.rsrp) dBm"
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
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.045)))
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
                        .fill(isActive ? activeColor : Color.primary.opacity(0.08))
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
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isActive ? activeColor.opacity(0.13) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isActive ? activeColor.opacity(0.3) : Color.primary.opacity(0.06), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func openMainWindow() {
        MainWindowCoordinator.openOrFocus(using: openWindow)
    }
}
