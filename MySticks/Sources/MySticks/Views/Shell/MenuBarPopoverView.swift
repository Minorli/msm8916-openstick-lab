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
                    title: L("下行", "Down"),
                    value: stick.isConnected && !stick.airplaneMode && stick.dataEnabled
                        ? String(format: "%.1f Mbps", stick.currentDownloadMbps)
                        : "—",
                    symbol: "arrow.down.circle.fill",
                    tint: .blue
                )
                metricPill(
                    title: L("上行", "Up"),
                    value: stick.isConnected && !stick.airplaneMode && stick.dataEnabled
                        ? String(format: "%.1f Mbps", stick.currentUploadMbps)
                        : "—",
                    symbol: "arrow.up.circle.fill",
                    tint: .teal
                )
            }

            // Control Center tiles
            VStack(spacing: 8) {
                let isFull4G = (stick.homeRoutingMode == .full4GAndHome)
                let needsTakeover = stick.isConnected && !store.macWiFiOnline && !isFull4G && !store.demoModeEnabled
                controlTile(
                    title: L("Mac 流量出口", "Mac Traffic Route"),
                    subtitle: needsTakeover
                        ? (store.macWiFiAssociated
                           ? L("\(store.macWiFiL3State.label) · 点此立即切 4G", "\(store.macWiFiL3State.label) · Tap for Full 4G")
                           : L("Wi-Fi 已断 · 点此立即切 4G 全部流量", "Wi-Fi off · Tap to switch to Full 4G"))
                        : (isFull4G ? L("全部流量经 4G（点此恢复分流）", "Full 4G active (tap for Split)") : L("仅内网分流（点此接管全部流量）", "Split Home Only (tap for Full 4G)")),
                    symbol: isFull4G ? "globe.americas.fill" : (needsTakeover ? "exclamationmark.triangle.fill" : "arrow.triangle.branch"),
                    isActive: stick.isConnected && (isFull4G || needsTakeover),
                    activeColor: needsTakeover ? .orange : .blue
                ) {
                    store.switchMacRoutingMode(isFull4G ? .splitHomeOnly : .full4GAndHome, for: stick.id)
                }
                .disabled(!stick.isConnected || store.isBusyAction)

                HStack(spacing: 8) {
                    controlTile(
                        title: L("隧道出口", "Tunnel"),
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
                        title: L("Wi-Fi 热点", "Hotspot"),
                        subtitle: stick.hotspot.enabled ? stick.hotspot.ssid : L("已关闭", "Off"),
                        symbol: "personalhotspot",
                        isActive: stick.isConnected && stick.hotspot.enabled,
                        activeColor: .green
                    ) {
                        store.toggleHotspot(for: stick.id)
                    }
                }

                HStack(spacing: 8) {
                    controlTile(
                        title: L("蜂窝数据", "Cellular"),
                        subtitle: stick.dataAllowed ? (stick.dataEnabled ? (stick.isRoaming ? L("漫游中", "Roaming") : stick.rf.networkType) : L("等待连接", "Connecting")) : L("已关闭", "Off"),
                        symbol: "antenna.radiowaves.left.and.right",
                        isActive: stick.isConnected && stick.dataEnabled && !stick.airplaneMode,
                        activeColor: .blue
                    ) {
                        store.toggleCellularData(for: stick.id)
                    }

                    controlTile(
                        title: L("飞行模式", "Airplane"),
                        subtitle: stick.airplaneMode ? L("已开启", "On") : L("已关闭", "Off"),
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
                .help(L("设置", "Settings"))

                Spacer()

                Button(L("打开主窗口", "Open Window")) {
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
                .help(L("退出 MySticks", "Quit MySticks"))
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
        if !stick.isConnected { return L("未连接设备", "No stick connected") }
        if stick.isBasebandBooting { return L("基带初始化中…", "Initializing modem…") }
        if stick.isSIMMissing { return L("未插 SIM 卡 · \(stick.workMode.title)", "No SIM · \(stick.workMode.title)") }
        let roam = stick.isRoaming ? L(" · 漫游", " · Roaming") : ""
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
