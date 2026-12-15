import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MessagesView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    @State private var selectedContact: String?
    @State private var draftMessage: String = ""
    @State private var newRecipient: String = ""
    @State private var isComposingNew: Bool = false

    @State private var query = ""
    @State private var filter = "全部"
    @State private var exportPrompt = false
    private var filteredThreads: [SMSThread] {
        stick.smsThreads.compactMap { thread in
            var result = thread
            result.messages = thread.messages.filter { msg in
                let match = query.isEmpty || thread.contact.contains(query) || msg.body.localizedCaseInsensitiveContains(query)
                switch filter {
                case "验证码": return match && msg.extractedOTP != nil
                case "当前卡": return match && !stick.simKey.isEmpty && msg.sim == stick.simKey
                case "转发异常": return match && ["pending", "failed", "expired", "cancelled"].contains(msg.delivery)
                default: return match
                }
            }
            return result.messages.isEmpty ? nil : result
        }
    }

    private var activeThread: SMSThread? {
        let list = filteredThreads
        return list.first { $0.contact == selectedContact } ?? list.first
    }

    private func exportSelection() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "MySticks-\(stick.label).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let rows = filteredThreads.flatMap { thread in
            thread.messages.map { message in
                ["number": thread.contact, "text": message.body, "delivery": message.delivery, "sim": message.sim,
                 "timestamp": message.date.ISO8601Format(), "direction": message.isIncoming ? "received" : "sent"]
            }
        }
        do {
            try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            store.showToast("已导出 \(rows.count) 条短信")
        } catch { store.showToast("导出失败，请检查保存位置") }
    }

    var body: some View {
        HStack(spacing: 0) {
            threadListPane
                .frame(width: 224)

            Divider()

            conversationPane
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if selectedContact == nil {
                selectedContact = stick.smsThreads.first?.contact
            }
            if let contact = selectedContact ?? stick.smsThreads.first?.contact {
                store.markThreadRead(contact: contact, stickID: stick.id)
            }
        }
        .onChange(of: stick.id) { _, _ in
            selectedContact = stick.smsThreads.first?.contact
            if let contact = selectedContact {
                store.markThreadRead(contact: contact, stickID: stick.id)
            }
        }
        .onChange(of: stick.smsThreads.count) { _, _ in
            if let contact = selectedContact ?? stick.smsThreads.first?.contact {
                store.markThreadRead(contact: contact, stickID: stick.id)
            }
        }
    }

    private var threadListPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("收件箱")
                    .font(.headline)
                Spacer()
                Button {
                    store.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("刷新")

                Button {
                    isComposingNew = true
                    newRecipient = ""
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(.borderless)
                .help("新建短信")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            VStack(spacing: 6) {
                TextField("搜索号码或正文", text: $query)
                HStack {
                    Picker("筛选", selection: $filter) {
                        ForEach(["全部","验证码","当前卡","转发异常"], id: \.self) { Text($0) }
                    }.labelsHidden()
                    Button("导出") { exportPrompt = true }.disabled(filteredThreads.isEmpty)
                        .confirmationDialog("将筛选出的短信保存为明文 JSON，可能包含验证码。", isPresented: $exportPrompt) {
                            Button("选取保存位置", action: exportSelection)
                        }
                }
            }.padding(10)
            List(filteredThreads, selection: $selectedContact) { thread in
                HStack(alignment: .top, spacing: 9) {
                    Circle()
                        .fill(thread.unreadCount > 0 ? Color.blue : Color.clear)
                        .frame(width: 7, height: 7)
                        .padding(.top, 5)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(thread.displayName)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Spacer()
                            if let lastDate = thread.lastMessage?.date {
                                Text(lastDate, style: .time)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(thread.lastMessage?.body ?? "")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .padding(.vertical, 4)
                .tag(thread.contact)
            }
            .listStyle(.inset)
            .onChange(of: selectedContact) { _, newVal in
                isComposingNew = false
                if let contact = newVal {
                    store.markThreadRead(contact: contact, stickID: stick.id)
                }
            }
        }
    }

    private var conversationPane: some View {
        VStack(spacing: 0) {
            HStack {
                if isComposingNew {
                    Text("收件人：")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField("手机号码", text: $newRecipient)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                } else if let thread = activeThread {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(thread.displayName)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(thread.contact)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .layoutPriority(1)
                } else {
                    Text("短信")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if stick.smsArchiveCount > 0 {
                    Text("\(stick.smsArchiveCount) 条已归档")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(.bar)

            Divider()

            ScrollView {
                LazyVStack(spacing: 12) {
                    if !isComposingNew, let thread = activeThread {
                        ForEach(thread.messages) { msg in
                            MessageBubbleView(
                                message: msg,
                                onCopyOTP: { otp in
                                    store.copyToClipboard(otp, label: "已复制验证码")
                                },
                                onDelete: { archiveOnly in
                                    store.deleteSMS(msg, for: stick.id, archiveOnly: archiveOnly)
                                }
                            )
                        }
                    } else if isComposingNew {
                        ContentUnavailableView(
                            "新短信",
                            systemImage: "paperplane",
                            description: Text("输入号码并在下方编写内容，通过 \(stick.label) 发送。")
                        )
                        .padding(.top, 80)
                    } else {
                        ContentUnavailableView(
                            "暂无短信",
                            systemImage: "message",
                            description: Text(stick.isSIMMissing
                                ? "插入 SIM 卡后将自动接收并归档短信。"
                                : "收到新短信或发送消息后将显示在这里。")
                        )
                        .padding(.top, 80)
                    }
                }
                .padding(18)
            }

            Divider()

            HStack(spacing: 10) {
                TextField("输入短信内容…", text: $draftMessage, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75)
                    )
                    .onSubmit {
                        submitDraft()
                    }

                Button {
                    submitDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 25))
                        .foregroundStyle(canSend ? .blue : .secondary.opacity(0.35))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
            }
            .padding(12)
            .background(.bar)
        }
    }

    private var canSend: Bool {
        let target = isComposingNew ? newRecipient : (activeThread?.contact ?? "")
        return !target.trimmingCharacters(in: .whitespaces).isEmpty
            && !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func submitDraft() {
        let target = isComposingNew
            ? newRecipient.trimmingCharacters(in: .whitespaces)
            : (activeThread?.contact ?? "")
        guard !target.isEmpty else { return }
        store.sendSMS(to: target, body: draftMessage, stickID: stick.id)
        draftMessage = ""
        if isComposingNew {
            selectedContact = target
            isComposingNew = false
        }
    }
}

private struct MessageBubbleView: View {
    let message: SMSMessage
    let onCopyOTP: (String) -> Void
    let onDelete: (Bool) -> Void
    @State private var confirmDelete = false

    var body: some View {
        HStack {
            if !message.isIncoming { Spacer(minLength: 48) }

            VStack(alignment: message.isIncoming ? .leading : .trailing, spacing: 5) {
                Text(message.body)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .textSelection(.enabled)
                    .foregroundStyle(message.isIncoming ? Color.primary : Color.white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(message.isIncoming ? Color(nsColor: .controlBackgroundColor) : Color.blue)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(message.isIncoming ? Color.primary.opacity(0.07) : Color.clear, lineWidth: 0.75)
                    )

                HStack(spacing: 8) {
                    if !message.sim.isEmpty { Text("卡 · " + String(message.sim.suffix(4))).font(.caption2) }
                    if let label = ["pending":"待转发","sent":"已转发","expired":"转发过期","failed":"转发失败","cancelled":"已取消"][message.delivery] {
                        Text(label).font(.caption2)
                    }
                    if let otp = message.extractedOTP, (0...300).contains(Date().timeIntervalSince(message.date)) {
                        Button {
                            onCopyOTP(otp)
                        } label: {
                            Label("复制 \(otp)", systemImage: "doc.on.doc")
                                .font(.caption.weight(.medium).monospacedDigit())
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    }

                    Text(message.date, format: .dateTime.month().day().hour().minute())
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("删除")
                    .confirmationDialog("选择删除范围", isPresented: $confirmDelete) {
                        Button("仅删除归档", role: .destructive) { onDelete(true) }
                        if !message.modemSMSID.isEmpty {
                            Button("从设备和归档中删除", role: .destructive) { onDelete(false) }
                        }
                    } message: {
                        Text("仍在设备里的短信可能再次归档。")
                    }
                }
            }

            if message.isIncoming { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity)
    }
}
