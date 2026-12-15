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
                Text("配对 USB 设备").font(.title2.bold())
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button("刷新") { Task { await reload() } }
            }
            Text("1917 和 1679 自动识别。其他棒子需先核验再配对。同一出厂序列号的设备请一次只插一台。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("待配对").font(.headline)
                    if devices.isEmpty { Text("未发现其他可配对的 USB 设备").foregroundStyle(.secondary) }
                    ForEach(devices, id: \.serial) { device in
                        HStack {
                            Text(device.serial).monospaced()
                            Text(device.model).foregroundStyle(.secondary)
                            Spacer()
                            Button("只读核验") {
                                run { candidate = try await store.bridge.pairingCandidate(device.serial) }
                            }
                        }
                    }
                    if let item = candidate {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("\(item.serial)  ·  UFI arm64  ·  \(item.remoteLabel)").bold()
                            Text("板号摘要  \(item.boardDigest.prefix(16))").monospaced()
                            Text(store.autoSyncAgentOnPlug ? "配对后将按当前设置自动安装或更新棒端服务。" : "配对后可手动安装或更新棒端服务。")
                            Button("确认配对") {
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
                    Text("已手动配对").font(.headline)
                    if records.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
                    ForEach(records) { item in
                        HStack {
                            Text(item.serial).monospaced()
                            Text(item.id).foregroundStyle(.secondary)
                            Spacer()
                            Button("取消配对") { removing = item }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            HStack { Spacer(); Button("完成") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(22).frame(width: 530, height: 430)
        .disabled(working || store.isBusyAction).interactiveDismissDisabled(working)
        .task { await reload() }
        .confirmationDialog("移除本机配对记录？棒端服务和数据将保留。", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { item in
            Button("取消配对", role: .destructive) {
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
