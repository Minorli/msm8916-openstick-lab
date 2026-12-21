import SwiftUI

struct DevicePairingView: View {
    @Bindable var store: StickStore
    @Environment(\.dismiss) private var dismiss
    @State private var devices: [ADBDeviceSummary] = []
    @State private var records: [PairedStick] = []
    @State private var candidate: PairedStick?
    @State private var removing: PairedStick?
    @State private var working = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("配对 USB 设备", "Pair USB Stick")).font(.title2.bold())
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button(L("刷新", "Refresh")) { Task { await reload() } }
            }
            Text(L("1917 和 1679 自动识别。其他棒子需先核验再配对。同一出厂序列号的设备请一次只插一台。",
                   "Known sticks are recognized automatically. Other MSM8916 OpenSticks require read-only verification before pairing. Connect one duplicate-serial stick at a time."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("待配对", "Available")).font(.headline)
                    if devices.isEmpty { Text(L("未发现其他可配对的 USB 设备", "No unpaired USB sticks found")).foregroundStyle(.secondary) }
                    ForEach(devices, id: \.serial) { device in
                        HStack {
                            Text(device.serial).monospaced()
                            Text(device.model).foregroundStyle(.secondary)
                            Spacer()
                            Button(L("只读核验", "Verify")) {
                                run { candidate = try await store.bridge.pairingCandidate(device.serial) }
                            }
                        }
                    }
                    if let item = candidate {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(item.serial)  ·  UFI arm64  ·  \(item.remoteLabel)").bold()
                            Text(L("板号摘要  \(item.boardDigest.prefix(16))", "Board ID  \(item.boardDigest.prefix(16))")).monospaced()
                            Text(store.autoSyncAgentOnPlug
                                 ? L("配对后将按当前设置自动安装或更新棒端服务。", "stickd will be installed or updated automatically after pairing.")
                                 : L("配对后可手动安装或更新棒端服务。", "You can install or update stickd manually after pairing."))
                            Button(L("确认配对", "Confirm Pairing")) {
                                run {
                                    try await store.bridge.pair(item)
                                    await reload()
                                    store.refreshNow()
                                }
                            }.buttonStyle(.borderedProminent)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                    Divider()
                    Text(L("已手动配对", "Paired Sticks")).font(.headline)
                    if records.isEmpty { Text(L("暂无记录", "None")).foregroundStyle(.secondary) }
                    ForEach(records) { item in
                        HStack {
                            Text(item.serial).monospaced()
                            Text(item.id).foregroundStyle(.secondary)
                            Spacer()
                            Button(L("取消配对", "Unpair")) { removing = item }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            HStack { Spacer(); Button(L("完成", "Done")) { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(22).frame(width: 530, height: 430)
        .disabled(working || store.isBusyAction).interactiveDismissDisabled(working)
        .task { await reload() }
        .confirmationDialog(L("移除本机配对记录？棒端服务和数据将保留。", "Remove this stick from Mac pairing list? On-stick agent and data remain intact."), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button(L("取消配对", "Unpair"), role: .destructive) {
                run { try await store.removePairing(item); await reload() }
            }
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }
        working = true
        message = ""
        candidate = nil
        Task {
            defer { working = false }
            do { try await action() } catch { message = error.localizedDescription }
        }
    }

    private func reload() async {
        candidate = nil
        message = ""
        records = DeviceRegistry().records
        devices = []
        do { devices = try await store.bridge.unpairedDevices() }
        catch { message = error.localizedDescription }
    }
}
