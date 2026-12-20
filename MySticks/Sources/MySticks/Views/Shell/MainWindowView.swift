import SwiftUI

struct MainWindowView: View {
    @Bindable var store: StickStore
    @State private var pairing = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 220, ideal: 238, max: 270)
        } detail: {
            detailContent
                .safeAreaInset(edge:.top) { NetworkTrialBar(store:store) }
                .overlay(alignment: .bottom) {
                    if let message = store.bannerMessage {
                        toastView(message)
                            .padding(.bottom, 18)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
        }
        .sheet(isPresented: $pairing) { DevicePairingView(store: store) }
        .navigationTitle(store.selectedSection.rawValue)
        .navigationSubtitle("\(store.selectedStick.label) · \(store.selectedStick.nickname)")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if store.demoModeEnabled {
                    Button("退出演示") {
                        store.toggleDemoMode()
                    }
                    .controlSize(.small)
                }

                if store.isBusyAction || store.isRefreshingLive {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    store.refreshNow()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .help("刷新设备状态")
            }
        }
    }

    private var sidebarContent: some View {
        List(selection: $store.selectedSection) {
            Section("设备") {
                ForEach(store.sticks) { stick in
                    Button {
                        store.selectStick(stick.id)
                    } label: {
                        StickSidebarRow(
                            stick: stick,
                            isSelected: stick.id == store.selectedStickID
                        )
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6))
                }
                Button { pairing = true } label: {
                    Label("配对 USB 设备", systemImage: "plus.circle")
                }.buttonStyle(.plain).disabled(store.demoModeEnabled || store.isBusyAction)
            }

            Section("功能") {
                ForEach(SidebarSection.allCases) { section in
                    NavigationLink(value: section) {
                        HStack {
                            Label(section.rawValue, systemImage: section.symbol)
                            Spacer()
                            if section == .comms && store.selectedStick.totalUnreadSMS > 0 {
                                Text("\(store.selectedStick.totalUnreadSMS)")
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(.blue))
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            sidebarFooter
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Circle()
                    .fill(store.selectedStick.transport.color)
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.selectedStick.transport.rawValue)
                        .font(.caption.weight(.medium))
                    Text(store.selectedStick.usbProtocol.displayName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if store.selectedStick.isConnected && store.selectedStick.wgActive {
                    Text(store.selectedStick.wgEgressMode.shortLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(store.selectedStick.wgEgressMode == .globalHome ? .purple : .blue)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                HStack {
                    Text("MySticks \(version)")
                    Spacer()
                    if store.selectedStick.isConnected && !store.demoModeEnabled {
                        Text(store.selectedStick.agentSyncState.badgeText)
                            .lineLimit(1)
                            .help(store.selectedStick.agentSyncState.detail ?? store.selectedStick.agentSyncState.badgeText)
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.bottom, 9)
            }
        }
        .background(.bar)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch store.selectedSection {
        case .overview:
            OverviewView(store: store, stick: store.selectedStick)
        case .comms:
            CommsView(store: store, stick: store.selectedStick)
        case .network:
            ModesNetworkView(store: store, stick: store.selectedStick)
        case .travel:
            TravelView(store: store, stick: store.selectedStick)
        case .device:
            DeviceView(store: store, stick: store.selectedStick)
        }
    }

    private func toastView(_ text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(text)
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }
}

private struct StickSidebarRow: View {
    let stick: StickDevice
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(stick.isConnected ? stick.accentColor.opacity(0.15) : Color.secondary.opacity(0.09))
                    .frame(width: 30, height: 30)
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(stick.isConnected ? stick.accentColor : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(stick.label)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    Text(stick.nickname)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 5) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 6, height: 6)
                    Text(statusSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.13) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.24) : Color.clear, lineWidth: 0.75)
        )
    }

    private var dotColor: Color {
        if !stick.isConnected { return .secondary.opacity(0.45) }
        if stick.isBasebandBooting { return .blue }
        if stick.airplaneMode || stick.isSIMMissing || !stick.dataEnabled { return .orange }
        return .green
    }

    private var statusSubtitle: String {
        if !stick.isConnected { return "离线" }
        if stick.airplaneMode { return "飞行模式" }
        if stick.isBasebandBooting { return "基带初始化中…" }
        if stick.isSIMMissing { return "无 SIM 卡" }
        if !stick.dataAllowed { return "\(stick.carrier) · 数据关" }
        if stick.isRoaming { return "\(stick.carrier) · 漫游" }
        return "\(stick.carrier) · \(stick.rf.rsrp) dBm"
    }
}
