import SwiftUI

struct PhoneView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    @State private var dialNumber: String = ""

    private let keys: [[(digit: String, letters: String)]] = [
        [("1", ""), ("2", "ABC"), ("3", "DEF")],
        [("4", "GHI"), ("5", "JKL"), ("6", "MNO")],
        [("7", "PQRS"), ("8", "TUV"), ("9", "WXYZ")],
        [("*", ""), ("0", "+"), ("#", "")]
    ]

    private var activeLiveCall: LiveCallRecord? {
        stick.liveCalls.first(where: { $0.isActiveOrConnecting })
    }

    private var terminatedCalls: [LiveCallRecord] {
        stick.liveCalls.filter(\.isTerminated)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                capabilityBanner

                HStack(alignment: .top, spacing: 18) {
                    dialPadCard
                    callStatusCard
                }
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var capabilityBanner: some View {
        let ready = (stick.voiceCapability == .signalingReadyNoAudio || stick.voiceCapability == .csFallbackOnly)
        let accent: Color = ready ? .blue : .orange
        return HStack(spacing: 11) {
            Image(systemName: ready ? "phone.badge.checkmark" : "info.circle.fill")
                .font(.title3)
                .foregroundStyle(accent)
            Text(stick.voiceCapability.localizedText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(accent.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(accent.opacity(0.2), lineWidth: 0.75))
    }

    private var dialPadCard: some View {
        let inActiveCall = activeLiveCall?.state.lowercased() == "active"
        return VStack(spacing: 15) {
            HStack {
                TextField(inActiveCall ? L("发送 DTMF 按键", "Send DTMF") : L("输入号码", "Phone Number"), text: $dialNumber)
                    .font(.system(size: 22, weight: .medium, design: .rounded).monospacedDigit())
                    .multilineTextAlignment(.center)
                    .textFieldStyle(.plain)

                if !dialNumber.isEmpty {
                    Button {
                        dialNumber.removeLast()
                    } label: {
                        Image(systemName: "delete.left.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.045)))

            VStack(spacing: 10) {
                ForEach(0..<keys.count, id: \.self) { row in
                    HStack(spacing: 12) {
                        ForEach(keys[row], id: \.digit) { item in
                            Button {
                                dialNumber.append(item.digit)
                                if inActiveCall {
                                    store.sendDTMF(item.digit, for: stick.id)
                                }
                            } label: {
                                VStack(spacing: 1) {
                                    Text(item.digit)
                                        .font(.system(size: 19, weight: .medium, design: .rounded))
                                    if !item.letters.isEmpty {
                                        Text(item.letters)
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 64, height: 50)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(Color.primary.opacity(0.045))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            let hasOngoing = (activeLiveCall != nil || store.activeCallNumber != nil)
            Button {
                if !hasOngoing {
                    store.startCall(number: dialNumber.isEmpty ? "10010" : dialNumber)
                } else {
                    store.hangupCall(activeLiveCall, for: stick.id)
                }
            } label: {
                Label(
                    !hasOngoing ? L("呼叫", "Call") : L("挂断", "Hang Up"),
                    systemImage: !hasOngoing ? "phone.fill" : "phone.down.fill"
                )
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(!hasOngoing ? .green : .red)
        }
        .padding(18)
        .frame(width: 274)
        .background(NativeCardBackground())
    }

    private var callStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("通话状态", "Call Status"))
                    .font(.headline)
                Spacer()
                Button {
                    store.refreshNow()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help(L("刷新", "Refresh"))
            }

            if let call = activeLiveCall {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Circle()
                            .fill(call.isRingingIn ? .blue : .green)
                            .frame(width: 8, height: 8)
                        Text(call.isIncoming ? L("来电 · \(call.stateDisplayName)", "Incoming · \(call.stateDisplayName)") : L("去电 · \(call.stateDisplayName)", "Outgoing · \(call.stateDisplayName)"))
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(formatDuration(store.activeCallDuration))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(call.number)
                        .font(.title2.weight(.semibold).monospacedDigit())

                    HStack(spacing: 10) {
                        if call.isRingingIn {
                            Button {
                                store.acceptCall(call, for: stick.id)
                            } label: {
                                Label(L("接听", "Answer"), systemImage: "phone.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.green)
                            .controlSize(.small)
                        }
                        Button(role: .destructive) {
                            store.hangupCall(call, for: stick.id)
                        } label: {
                            Label(call.isRingingIn ? L("拒接", "Decline") : L("挂断", "Hang Up"), systemImage: "phone.down.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                    }
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill((call.isRingingIn ? Color.blue : Color.green).opacity(0.09)))
            } else if let number = store.activeCallNumber {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Circle().fill(.green).frame(width: 8, height: 8)
                        Text(L("正在呼叫…", "Calling…"))
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(formatDuration(store.activeCallDuration))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(number)
                        .font(.title2.weight(.semibold).monospacedDigit())
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.green.opacity(0.09)))
            } else {
                Text(L("当前无通话。收到来电时将弹出系统通知并可在此接听或拒接。", "No active call. Incoming calls trigger a macOS notification and can be answered or declined here."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if !terminatedCalls.isEmpty {
                Divider()
                HStack {
                    Text(L("最近通话", "Recent Calls"))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button(L("清空", "Clear")) {
                        store.clearTerminatedCalls(for: stick.id)
                    }
                    .controlSize(.mini)
                }
                VStack(spacing: 6) {
                    ForEach(terminatedCalls) { call in
                        HStack {
                            Image(systemName: call.isIncoming ? "phone.arrow.down.left" : "phone.arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(call.number)
                                .font(.caption.monospacedDigit().weight(.medium))
                            Spacer()
                            Text(call.stateDisplayName)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                            Button(L("回拨", "Redial")) {
                                dialNumber = call.number
                                store.startCall(number: call.number)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.03)))
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 7) {
                Text(L("硬件通道", "Hardware Path"))
                    .font(.subheadline.weight(.semibold))
                checklistRow(L("SIM 语音注册", "SIM Voice Registration"), passed: !stick.isSIMMissing && !stick.voiceEmergencyOnly)
                checklistRow(L("基带语音信令（拨号 / 接听 / DTMF）", "Modem Voice Signaling (Dial / Answer / DTMF)"), passed: !stick.isSIMMissing)
                checklistRow(L("内核音频声卡（ALSA）", "Kernel Audio Card (ALSA)"), passed: stick.hasSoundCard)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeCardBackground())
    }

    private func checklistRow(_ text: String, passed: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: passed ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(passed ? .green : .secondary)
            Text(text)
                .font(.caption)
                .foregroundStyle(passed ? .primary : .secondary)
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
