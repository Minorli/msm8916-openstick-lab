import SwiftUI

struct LabDiagnosticsView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                agentSyncCard
                rfDetailCard
                liveProbeCard
                hardwareRecoveryCard
                eventLogCard
            }
            .padding(22)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var agentSyncCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("棒内 Agent (stickd) 生命周期管理")
                            .font(.headline)
                        Text(stick.agentSyncState.badgeText)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(stick.agentSyncState.needsAction ? Color.orange.opacity(0.16) : Color.green.opacity(0.16)))
                            .foregroundStyle(stick.agentSyncState.needsAction ? .orange : .green)
                    }
                    if let bundled = store.bundledAgentManifest {
                        Text("应用内置：v\(bundled.agentVersion) (\(bundled.arch) · sha256 \(bundled.sha256.prefix(10))) | 棒内运行：\(stick.installedAgentSHA.isEmpty ? "未安装" : String(stick.installedAgentSHA.prefix(10)))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Toggle("插棒自动静默更新", isOn: $store.autoSyncAgentOnPlug)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)
            }

            HStack(spacing: 10) {
                Button {
                    store.deployOrUpgradeAgent(for: stick.id)
                } label: {
                    Label("原子部署 / 强制同步 stickd", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)

                Button(role: .destructive) {
                    store.uninstallAgent(for: stick.id)
                } label: {
                    Label("干净卸载 /opt/mysticks", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || stick.installedAgentSHA.isEmpty || store.isBusyAction)

                Spacer()
                if !stick.agentCapabilities.isEmpty {
                    Text("已启用 \(stick.agentCapabilities.count) 项原子能力")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var rfDetailCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("硬件与射频遥测")
                    .font(.headline)
                Spacer()
                Button("复制脱敏摘要") {
                    let summary = """
                    Stick \(stick.label) (\(stick.nickname))
                    OS: \(stick.firmwareVersion) | Kernel: \(stick.kernelVersion)
                    Modem: \(stick.modemRevision) | State: \(stick.modemState) (\(stick.modemFailedReason.isEmpty ? "ok" : stick.modemFailedReason))
                    Bands: \(stick.supportedBands.joined(separator: ", "))
                    USB Functions: \(stick.activeUSBFunctions.joined(separator: ", "))
                    USB IP: \(stick.managementIP) | Wi-Fi IP: \(stick.wifiIP)
                    """
                    store.copyToClipboard(summary, label: "已复制脱敏摘要")
                }
                .controlSize(.small)
            }

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 12
            ) {
                metricCell("基带版本", stick.modemRevision, "ModemManager 上报")
                metricCell("Modem 状态", stick.isSIMMissing ? "sim-missing" : stick.modemState, "支持频段 \(stick.supportedBands.joined(separator: "/"))")
                metricCell("USB 功能", stick.activeUSBFunctions.isEmpty ? stick.usbProtocol.rawValue : stick.activeUSBFunctions.joined(separator: " + "), "configfs 当前激活")
                metricCell("RSRP / SINR", stick.isSIMMissing ? "无卡" : "\(stick.rf.rsrp) dBm / \(String(format: "%.1f", stick.rf.sinr)) dB", "蜂窝射频质量")
                metricCell("音频通路", stick.hasSoundCard ? "检测到 ALSA 声卡" : "无 ALSA 声卡", stick.voiceEmergencyOnly ? "Voice: 仅紧急呼叫" : "Voice: 就绪")
                metricCell("存储 / 内存", stick.diskSummary, "内存 \(stick.memoryUsedMB)/\(stick.memoryTotalMB) MB")
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var liveProbeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("实机只读诊断终端")
                    .font(.headline)
                Spacer()
                Picker("诊断项", selection: $store.selectedDiagnosticPreset) {
                    ForEach(DiagnosticPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 240)

                Button {
                    store.runDiagnostic(store.selectedDiagnosticPreset)
                } label: {
                    if store.isRunningDiagnostic {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("运行诊断", systemImage: "play.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isRunningDiagnostic)
            }

            ScrollView {
                Text(store.diagnosticOutput)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(minHeight: 130, maxHeight: 220)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.045)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.75)
            )
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var hardwareRecoveryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("硬件通道与快捷操作")
                .font(.headline)

            HStack(spacing: 12) {
                Button {
                    store.setUSBProtocol(.cdcNCM, for: stick.id)
                } label: {
                    Label("临时切换 USB 为 CDC NCM + ADB", systemImage: "cable.connector")
                }
                .buttonStyle(.borderedProminent)

                Button {
                    store.setUSBProtocol(.rndis, for: stick.id)
                } label: {
                    Label("恢复 RNDIS + ADB", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(.bordered)

                Button {
                    store.refreshNow()
                } label: {
                    Label("重新探测实机", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)

                Spacer()

                Text("通道：\(stick.transport.rawValue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var eventLogCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("实时事件日志")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(stick.logs) { entry in
                    HStack(alignment: .top, spacing: 10) {
                        Text(entry.date, format: .dateTime.hour().minute().second())
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.tertiary)
                        Text(entry.level.rawValue)
                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                            .foregroundStyle(entry.level.color)
                            .frame(width: 36, alignment: .leading)
                        Text(entry.message)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.04)))
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private func metricCell(_ title: String, _ value: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .lineLimit(1)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.035)))
    }
}
