import SwiftUI

struct MainWindowView: View {
    @Bindable var store: StickStore
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 225, ideal: 245, max: 280)
        } detail: {
            detailContent
                .overlay(alignment: .bottom) {
                    if let message = store.bannerMessage {
                        toastView(message)
                            .padding(.bottom, 18)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
        }
        .navigationTitle(store.selectedSection.rawValue)
        .navigationSubtitle("\(store.selectedStick.label) · \(store.selectedStick.nickname)")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if store.isBusyAction || store.isRefreshingLive {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    store.refreshNow()
                } label: {
                    Label("刷新实机", systemImage: "arrow.clockwise")
                }
                .help("立即通过 ADB 同步当前插入棒子的实时状态")

                Button {
                    store.toggleDemoMode()
                } label: {
                    Label(
                        store.demoModeEnabled ? "退出模拟" : "演示模式",
                        systemImage: store.demoModeEnabled ? "cpu.fill" : "sparkles"
                    )
                }
                .help("在无 SIM 卡时切换演示模拟数据，预览满格 LTE 曲线和短信体验")
            }
        }
    }

    private var sidebarContent: some View {
        List(selection: $store.selectedSection) {
            Section("我的棒子") {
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
                    .listRowInsets(EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6))
                }
            }

            Section("控制面板") {
                ForEach(SidebarSection.allCases) { section in
                    NavigationLink(value: section) {
                        HStack {
                            Label(section.rawValue, systemImage: section.symbol)
                            Spacer()
                            if section == .messages && store.selectedStick.totalUnreadSMS > 0 {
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
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 8) {
                Circle()
                    .fill(store.selectedStick.transport.color)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.selectedStick.transport.rawValue)
                        .font(.caption.weight(.medium))
                    Text("OpenStick · \(store.selectedStick.usbProtocol.rawValue)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .padding(.top, 4)
        }
        .background(.bar)
    }

    @ViewBuilder
    private var detailContent: some View {
        switch store.selectedSection {
        case .overview:
            OverviewView(store: store, stick: store.selectedStick)
        case .modes:
            ModesNetworkView(store: store, stick: store.selectedStick)
        case .messages:
            MessagesView(store: store, stick: store.selectedStick)
        case .phone:
            PhoneView(store: store, stick: store.selectedStick)
        case .lab:
            LabDiagnosticsView(store: store, stick: store.selectedStick)
        }
    }

    private func toastView(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(text)
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 12, y: 6)
    }
}

private struct StickSidebarRow: View {
    let stick: StickDevice
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(stick.isConnected ? stick.accentColor.opacity(0.16) : Color.secondary.opacity(0.1))
                    .frame(width: 32, height: 32)
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.system(size: 14, weight: .semibold))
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
                HStack(spacing: 6) {
                    Circle()
                        .fill(stick.isConnected ? (stick.airplaneMode ? .orange : .green) : .secondary.opacity(0.5))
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
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor.opacity(0.28) : Color.clear, lineWidth: 1)
        )
    }

    private var statusSubtitle: String {
        if !stick.isConnected { return "离线" }
        if stick.airplaneMode { return "飞行模式" }
        if stick.isSIMMissing { return "已连 ADB · 未插卡" }
        return "\(stick.carrier) · \(stick.rf.rsrp) dBm"
    }
}
