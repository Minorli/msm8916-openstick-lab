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

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                capabilityBanner

                HStack(alignment: .top, spacing: 20) {
                    dialPadCard
                    callStatusCard
                }
            }
            .padding(22)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var capabilityBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "info.circle.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("语音通话能力说明")
                    .font(.subheadline.weight(.semibold))
                Text(stick.voiceCapability.rawValue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.orange.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.25), lineWidth: 0.75)
        )
    }

    private var dialPadCard: some View {
        VStack(spacing: 16) {
            HStack {
                TextField("输入号码", text: $dialNumber)
                    .font(.system(size: 24, weight: .medium, design: .rounded).monospacedDigit())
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
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.05)))

            VStack(spacing: 10) {
                ForEach(0..<keys.count, id: \.self) { row in
                    HStack(spacing: 14) {
                        ForEach(keys[row], id: \.digit) { item in
                            Button {
                                dialNumber.append(item.digit)
                            } label: {
                                VStack(spacing: 1) {
                                    Text(item.digit)
                                        .font(.system(size: 20, weight: .medium, design: .rounded))
                                    if !item.letters.isEmpty {
                                        Text(item.letters)
                                            .font(.system(size: 9, weight: .medium))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 64, height: 52)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.primary.opacity(0.05))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Button {
                if store.activeCallNumber == nil {
                    store.startCall(number: dialNumber.isEmpty ? "10010" : dialNumber)
                } else {
                    store.endCall()
                }
            } label: {
                Label(
                    store.activeCallNumber == nil ? (stick.isLiveHardware && !stick.isSIMMissing ? "发起呼叫" : "拨号测试") : "挂断",
                    systemImage: store.activeCallNumber == nil ? "phone.fill" : "phone.down.fill"
                )
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(store.activeCallNumber == nil ? .green : .red)
        }
        .padding(20)
        .frame(width: 280)
        .background(NativeCardBackground())
    }

    private var callStatusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("音频桥接与呼叫状态")
                .font(.headline)

            if let number = store.activeCallNumber {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Circle().fill(.green).frame(width: 9, height: 9)
                        Text("正在呼叫（模拟）")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(formatDuration(store.activeCallDuration))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(number)
                        .font(.title2.weight(.semibold).monospacedDigit())
                    Text("音频路由：Mac 内置麦克风 / 扬声器 ⇄ USB PCM 桥接（待实机验证）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.green.opacity(0.09)))
            } else {
                Text("当前无进行中的通话。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("真机打通通话需验证的三件事")
                    .font(.subheadline.weight(.semibold))
                checklistRow("1. SIM 卡与运营商支持语音业务（非纯数据物联卡）")
                checklistRow("2. 当前基带固件（MPSS）允许 CS 回落或 IMS VoLTE")
                checklistRow("3. Linux 侧 ALSA PCM 音频通路可采集并转发至 macOS")
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeCardBackground())
    }

    private func checklistRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "circle.dashed")
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func formatDuration(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
