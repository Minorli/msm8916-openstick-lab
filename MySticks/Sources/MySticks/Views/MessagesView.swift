import SwiftUI

struct MessagesView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    @State private var selectedContact: String?
    @State private var draftMessage: String = ""
    @State private var newRecipient: String = ""
    @State private var isComposingNew: Bool = false

    private var activeThread: SMSThread? {
        if let selectedContact,
           let thread = stick.smsThreads.first(where: { $0.contact == selectedContact }) {
            return thread
        }
        return stick.smsThreads.first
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

            List(stick.smsThreads, selection: $selectedContact) { thread in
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
                                onDelete: {
                                    store.deleteSMS(msg, for: stick.id)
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
    let onDelete: () -> Void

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
                    if let otp = message.extractedOTP {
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
                        onDelete()
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("删除")
                }
            }

            if message.isIncoming { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity)
    }
}
