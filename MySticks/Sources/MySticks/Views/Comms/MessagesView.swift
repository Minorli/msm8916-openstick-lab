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
            store.showToast(L("已导出 \(rows.count) 条短信", "Exported \(rows.count) messages"))
        } catch { store.showToast(L("导出失败，请检查保存位置", "Export failed; check destination folder")) }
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
                Text(L("收件箱", "Inbox"))
                    .font(.headline)
                Spacer()
                Button {
                    store.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help(L("刷新", "Refresh"))

                Button {
                    isComposingNew = true
                    newRecipient = ""
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .buttonStyle(.borderless)
                .help(L("新建短信", "New SMS"))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            VStack(spacing: 6) {
                TextField(L("搜索号码或正文", "Search number or text"), text: $query)
                HStack {
                    Picker(L("筛选", "Filter"), selection: $filter) {
                        Text(L("全部", "All")).tag("全部")
                        Text(L("验证码", "OTP")).tag("验证码")
                        Text(L("当前卡", "Current SIM")).tag("当前卡")
                        Text(L("转发异常", "Forward Error")).tag("转发异常")
                    }.labelsHidden()
                    Button(L("导出", "Export")) { exportPrompt = true }.disabled(filteredThreads.isEmpty)
                        .confirmationDialog(L("将筛选出的短信保存为明文 JSON，可能包含验证码。", "Export filtered messages as plaintext JSON (may contain OTP codes)."), isPresented: $exportPrompt) {
                            Button(L("选取保存位置", "Choose Destination"), action: exportSelection)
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
                    Text(L("收件人：", "To:"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    TextField(L("手机号码", "Phone number"), text: $newRecipient)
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
                    Text(L("短信", "Messages"))
                        .font(.headline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if stick.smsArchiveCount > 0 {
                    Text(L("\(stick.smsArchiveCount) 条已归档", "\(stick.smsArchiveCount) archived"))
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
                                    store.copyToClipboard(otp, label: L("已复制验证码", "Copied OTP"))
                                },
                                onDelete: { archiveOnly in
                                    store.deleteSMS(msg, for: stick.id, archiveOnly: archiveOnly)
                                }
                            )
                        }
                    } else if isComposingNew {
                        ContentUnavailableView(
                            L("新短信", "New Message"),
                            systemImage: "paperplane",
                            description: Text(L("输入号码并在下方编写内容，通过 \(stick.label) 发送。", "Enter a number and type your message below to send via \(stick.label)."))
                        )
                        .padding(.top, 80)
                    } else {
                        ContentUnavailableView(
                            L("暂无短信", "No Messages"),
                            systemImage: "message",
                            description: Text(stick.isSIMMissing
                                ? L("插入 SIM 卡后将自动接收并归档短信。", "Insert a SIM card to receive and archive SMS automatically.")
                                : L("收到新短信或发送消息后将显示在这里。", "Incoming and outgoing SMS will appear here."))
                        )
                        .padding(.top, 80)
                    }
                }
                .padding(18)
            }

            Divider()

            HStack(spacing: 10) {
                TextField(L("输入短信内容…", "Type an SMS message…"), text: $draftMessage, axis: .vertical)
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
                    if !message.sim.isEmpty { Text(L("卡 · ", "SIM · ") + String(message.sim.suffix(4))).font(.caption2) }
                    if let label = [
                        "pending": L("待转发", "Pending"),
                        "sent": L("已转发", "Forwarded"),
                        "expired": L("转发过期", "Expired"),
                        "failed": L("转发失败", "Failed"),
                        "cancelled": L("已取消", "Cancelled")
                    ][message.delivery] {
                        Text(label).font(.caption2)
                    }
                    if let otp = message.extractedOTP, (0...300).contains(Date().timeIntervalSince(message.date)) {
                        Button {
                            onCopyOTP(otp)
                        } label: {
                            Label(L("复制 \(otp)", "Copy \(otp)"), systemImage: "doc.on.doc")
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
                    .help(L("删除", "Delete"))
                    .confirmationDialog(L("选择删除范围", "Delete Message"), isPresented: $confirmDelete) {
                        Button(L("仅删除归档", "Delete from Archive Only"), role: .destructive) { onDelete(true) }
                        if !message.modemSMSID.isEmpty {
                            Button(L("从设备和归档中删除", "Delete from SIM & Archive"), role: .destructive) { onDelete(false) }
                        }
                    } message: {
                        Text(L("仍在设备里的短信可能再次归档。", "Messages still stored on the SIM may be re-archived."))
                    }
                }
            }

            if message.isIncoming { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity)
    }
}
