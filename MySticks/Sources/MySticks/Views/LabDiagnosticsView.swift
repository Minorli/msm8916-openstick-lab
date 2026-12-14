import Charts
import SwiftUI

struct LabDiagnosticsView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    @State private var pinDraft: String = ""
    @State private var webhookURLDraft: String = ""
    @State private var webhookKindDraft: String = "bark"
    @State private var autoCleanDraft: Bool = false
    @State private var lpaCodeDraft: String = ""
    @State private var showAdvancedTools: Bool = false
    @State private var revealSensitiveIdentity: Bool = false
    @State private var selectedBands: Set<String> = ["eutran-1", "eutran-3", "eutran-5"]
    @State private var lock4GOnly: Bool = true
    @State private var confirmReboot: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                agentSyncCard
                simIdentityCard
                rfDetailCard
                dailyTrafficHistoryCard
                radioAndHardwareCard
                safetyShieldCard
                smsWebhookCard
                euiccCard
                liveProbeCard
                hardwareRecoveryCard
                advancedToolsCard
                eventLogCard
            }
            .padding(22)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncDrafts() }
        .onChange(of: stick.id) { _, _ in syncDrafts() }
        .onChange(of: stick.webhookURL) { _, v in if webhookURLDraft.isEmpty { webhookURLDraft = v } }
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
                        Text("内置：v\(bundled.agentVersion) (bundle \(bundled.effectiveBundleSHA.prefix(8))) | 棒内运行：\(stick.installedAgentSHA.isEmpty ? "未安装" : String(stick.installedAgentSHA.prefix(10)))")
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

    private var safetyShieldCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("防变砖护盾、闪存延寿与热点安全")
                    .font(.headline)
                Spacer()
                if stick.sshWeakPasswordWarn {
                    Label("SSH root 疑似弱口令", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                } else {
                    Label("时间已自动对齐", systemImage: "clock.badge.checkmark")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.green)
                }
            }

            // 1. Modem Calibration Cold Backup Vault
            HStack(spacing: 12) {
                Image(systemName: stick.backupStatus.isBackedUp ? "checkmark.shield.fill" : "shield.lefthalf.filled.badge.checkmark")
                    .font(.title2)
                    .foregroundStyle(stick.backupStatus.isBackedUp ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("基带射频校准分区冷备份（fsg / fsc / modemst1 / modemst2）")
                        .font(.subheadline.weight(.medium))
                    Text(stick.backupStatus.isBackedUp
                         ? "已安全冷备份 \(stick.backupStatus.partitionCount) 个关键分区至本机 Application Support（不进 Git）。"
                         : "尚未备份！建议立即导出至本机安全保险箱，防止意外掉电损坏基带校准分区。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if stick.backupStatus.isBackedUp {
                    Button("打开目录") { store.revealBackupFolder(for: stick.id) }
                        .controlSize(.small)
                }
                Button(stick.backupStatus.isBackedUp ? "重新备份" : "立即冷备份") {
                    store.backupModemPartitions(for: stick.id)
                }
                .buttonStyle(.borderedProminent)
                .tint(stick.backupStatus.isBackedUp ? .blue : .orange)
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.035)))

            // 2. eMMC Flash-Guard Toggle
            Toggle(isOn: Binding(
                get: { stick.flashGuardEnabled },
                set: { _ in store.toggleFlashGuard(for: stick.id) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("eMMC 闪存延寿模式（systemd-journald 仅写内存）")
                        .font(.subheadline)
                    Text("将系统日志限制在 16 MB 内存 tmpfs，杜绝 7×24 常驻或突然拔电磨损 eMMC。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Divider()

            // 3. Hotspot Web UI PIN (protects 10.42.0.1:17917 from Wi-Fi guests)
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("热点 Web 管理台 PIN（保护 10.42.0.1:17917）")
                        .font(.subheadline)
                    Text("当前 PIN：\(stick.webPIN.isEmpty ? "待同步" : stick.webPIN)（本机 Mac 免输，手机连热点访问需输入）")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !stick.webPIN.isEmpty {
                    Button("复制 PIN") { store.copyToClipboard(stick.webPIN, label: "已复制管理 PIN") }
                        .controlSize(.small)
                }
                TextField("新 PIN (4~16位)", text: $pinDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                Button("更新") {
                    store.updateWebPIN(pinDraft, for: stick.id)
                    pinDraft = ""
                }
                .controlSize(.small)
                .disabled(pinDraft.count < 4 || !stick.isLiveHardware)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var smsWebhookCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("短信本地归档、SIM 防满溢与远程转发")
                        .font(.headline)
                    Text("已本地持久化 \(stick.smsArchiveCount) 条短信（/opt/mysticks/data/sms.json），插充电宝或放家里时也可通过 Webhook 推验证码到手机。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Picker("类型", selection: $webhookKindDraft) {
                    Text("Bark").tag("bark")
                    Text("JSON POST").tag("json")
                }
                .labelsHidden()
                .frame(width: 110)

                TextField("例如 https://api.day.app/<你的Key> 或自定义 Webhook URL", text: $webhookURLDraft)
                    .textFieldStyle(.roundedBorder)

                Button("保存") {
                    store.saveWebhook(url: webhookURLDraft, kind: webhookKindDraft, autoClean: autoCleanDraft, for: stick.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!stick.isLiveHardware)
            }

            Toggle("本地归档后自动清理 SIM 卡旧短信槽位（防止 20~50 条存满拒收新验证码）", isOn: $autoCleanDraft)
                .toggleStyle(.switch)
                .font(.caption)
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var euiccCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("消费级 eUICC / eSIM 写卡接口（lpac · QMI UIM 1.36）")
                            .font(.headline)
                        Text(stick.lpacInstalled ? "lpac 已就绪" : "待放入 lpac")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(stick.lpacInstalled ? Color.green.opacity(0.16) : Color.secondary.opacity(0.14)))
                            .foregroundStyle(stick.lpacInstalled ? .green : .secondary)
                    }
                    Text(stick.euiccMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("刷新 eUICC") {
                    store.refreshEUICCInfo(for: stick.id)
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware)
            }

            if stick.lpacInstalled {
                HStack(spacing: 8) {
                    TextField("粘贴 LPA:1$SM-DP+$MatchingID 激活码", text: $lpaCodeDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("下载写卡") {
                        store.downloadEUICCProfile(activationCode: lpaCodeDraft, for: stick.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!lpaCodeDraft.hasPrefix("LPA:1$"))
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var simIdentityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("设备身份、本机号码与 SIM 卡片信息")
                        .font(.headline)
                    Text("实时采集自基带与 SIM（默认脱敏遮罩，仅本地显示，严禁写入 Git）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    revealSensitiveIdentity.toggle()
                } label: {
                    Label(revealSensitiveIdentity ? "隐藏明文" : "显示明文", systemImage: revealSensitiveIdentity ? "eye.slash" : "eye")
                }
                .controlSize(.small)
            }

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 10
            ) {
                identityCell("本机号码", raw: stick.ownNumber, subtitle: stick.simOperatorName.isEmpty ? stick.carrier : stick.simOperatorName, keepPrefix: 5, keepSuffix: 3)
                identityCell("设备 IMEI", raw: stick.imei, subtitle: "基带 \(stick.modemRevision)", keepPrefix: 6, keepSuffix: 3)
                identityCell("SIM ICCID", raw: stick.iccid, subtitle: stick.activeSIMSlot == 1 ? "外置实体卡槽" : "板载 MFF2 贴片卡", keepPrefix: 6, keepSuffix: 4)
                identityCell("SIM IMSI", raw: stick.imsi, subtitle: "运营商标识", keepPrefix: 5, keepSuffix: 3)
                identityCell("蜂窝 IP (wwan0)", raw: stick.ipAddress, subtitle: "APN: \(stick.apn)", keepPrefix: 7, keepSuffix: 3)
                identityCell("板卡指纹 (eMMC)", raw: stick.boardID, subtitle: "USB SN: \(stick.adbSerial ?? "—")", keepPrefix: 4, keepSuffix: 4)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private func identityCell(_ title: String, raw: String, subtitle: String, keepPrefix: Int, keepSuffix: Int) -> some View {
        let hasValue = !raw.isEmpty && raw != "—" && raw != "--"
        let display = hasValue ? (revealSensitiveIdentity ? raw : StickDevice.maskSensitive(raw, keepPrefix: keepPrefix, keepSuffix: keepSuffix)) : "—"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if hasValue {
                    Button {
                        store.copyToClipboard(raw, label: "已复制 \(title)")
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("复制 \(title)")
                }
            }
            Text(display)
                .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .textSelection(.enabled)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.035)))
    }

    private var dailyTrafficHistoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("历史流量统计（QMI 基带按日持久化）")
                        .font(.headline)
                    Text("本月累计 \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB)) · 今日 \(StickDevice.formatDataAmount(mb: stick.todayUsedMB)) · 本次开机 \(StickDevice.formatDataAmount(mb: stick.sessionUsedMB))（优雅关机自动落盘至 /opt/mysticks/data/traffic.json）")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(role: .destructive) {
                    store.resetMonthlyTraffic(for: stick.id)
                } label: {
                    Label("清零本月", systemImage: "arrow.counterclockwise")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
            }

            if stick.dailyTraffic.isEmpty {
                Text("暂无按日历史记录，联网产生流量后将自动记录近 30 天每日用量。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 12)
            } else {
                Chart(stick.dailyTraffic.suffix(14)) { pt in
                    BarMark(
                        x: .value("日期", pt.shortDate),
                        y: .value("流量 (MB)", pt.totalMB)
                    )
                    .foregroundStyle(Color.blue.gradient)
                    .cornerRadius(4)
                }
                .chartYAxisLabel("MB")
                .frame(height: 130)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var radioAndHardwareCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("射频锁频段、夜间熄灯与硬件维护")
                        .font(.headline)
                    Text("高阶实用控制（收纳于实验室，不打扰主界面）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(stick.allowedMode.isEmpty ? "当前：自动" : stick.allowedMode)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            // 1. LTE Mode & Band Lock
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Toggle("锁定纯 4G LTE（防止信号波动回落 3G/2G）", isOn: $lock4GOnly)
                        .toggleStyle(.switch)
                        .font(.subheadline)
                    Spacer()
                }

                HStack(spacing: 8) {
                    Text("LTE 频段锁：")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(["eutran-1", "eutran-3", "eutran-5"], id: \.self) { band in
                        let label = band.replacingOccurrences(of: "eutran-", with: "Band ")
                        let isOn = selectedBands.contains(band)
                        Button {
                            if isOn && selectedBands.count > 1 {
                                selectedBands.remove(band)
                            } else {
                                selectedBands.insert(band)
                            }
                        } label: {
                            Text(label)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(isOn ? Color.blue.opacity(0.18) : Color.primary.opacity(0.06)))
                                .foregroundStyle(isOn ? .blue : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Button("恢复全频段") {
                        selectedBands = ["eutran-1", "eutran-3", "eutran-5"]
                        lock4GOnly = false
                        store.applyRadioPolicy(allowedMode: "2g|3g|4g", bands: ["eutran-1", "eutran-3", "eutran-5"], for: stick.id)
                    }
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || store.isBusyAction)

                    Button("应用锁频") {
                        let mode = lock4GOnly ? "4g" : "2g|3g|4g"
                        store.applyRadioPolicy(allowedMode: mode, bands: Array(selectedBands).sorted(), for: stick.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || selectedBands.isEmpty || store.isBusyAction)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.035)))

            // 2. Night LED Mute
            Toggle(isOn: Binding(
                get: { stick.ledsMuted },
                set: { _ in store.toggleLEDsMuted(for: stick.id) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("夜间熄灯模式（熄灭棒身全部物理 LED 指示灯）")
                        .font(.subheadline)
                    Text("关闭 blue:wan / green:wlan / red:power 三颗物理灯，夜间插床头或充电宝不刺眼。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(!stick.isLiveHardware)

            Divider()

            // 3. Baseband Soft Reset & Safe Reboot
            HStack(spacing: 10) {
                Button {
                    store.softResetModem(for: stick.id)
                } label: {
                    Label("软重置基带与 SIM", systemImage: "antenna.radiowaves.left.and.right.circle")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)

                Button(role: .destructive) {
                    confirmReboot = true
                } label: {
                    Label("安全重启棒子", systemImage: "restart.circle")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
                .confirmationDialog("确认重启 \(stick.label)？", isPresented: $confirmReboot) {
                    Button("立即安全重启（先落盘流量）", role: .destructive) {
                        store.rebootStick(for: stick.id)
                    }
                    Button("取消", role: .cancel) {}
                }

                Spacer()
                Text("重启前自动落盘流量统计，冷启动自动恢复 CDC NCM 与 WireGuard。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var rfDetailCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("实时蜂窝射频与基站小区遥测")
                    .font(.headline)
                Spacer()
                Button("复制脱敏摘要") {
                    let summary = """
                    Stick \(stick.label) (\(stick.nickname))
                    OS: \(stick.firmwareVersion) | Kernel: \(stick.kernelVersion)
                    Modem: \(stick.modemRevision) | State: \(stick.modemState) (\(stick.modemFailedReason.isEmpty ? "ok" : stick.modemFailedReason))
                    Band: \(stick.rf.band) (EARFCN \(stick.earfcn)) | RSRP \(stick.rf.rsrp) dBm / RSRQ \(stick.rf.rsrq) dB / SINR \(String(format: "%.1f", stick.rf.sinr)) dB
                    Cell: PCI \(stick.rf.pci) | CID \(stick.rf.cellID) | TAC \(stick.tac)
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
                metricCell("驻留频段 / 频点", stick.isSIMMissing ? "无卡" : stick.rf.band, stick.earfcn > 0 ? "EARFCN \(stick.earfcn) · 支持 \(stick.supportedBands.joined(separator: "/"))" : "支持 \(stick.supportedBands.joined(separator: "/"))")
                metricCell("RSRP / RSRQ", stick.isSIMMissing ? "无卡" : "\(stick.rf.rsrp) dBm / \(stick.rf.rsrq) dB", "SINR \(String(format: "%.1f", stick.rf.sinr)) dB · \(stick.rf.qualityLabel)")
                metricCell("基站小区 (PCI / CID)", stick.isSIMMissing ? "—" : "PCI \(stick.rf.pci) · \(stick.rf.cellID)", stick.tac.isEmpty ? "Modem: \(stick.modemState)" : "TAC \(stick.tac) · \(stick.modemState)")
                metricCell("USB 功能", stick.activeUSBFunctions.isEmpty ? stick.usbProtocol.rawValue : stick.activeUSBFunctions.joined(separator: " + "), "供电模式：\(stick.powerSource)")
                metricCell("音频与语音通路", stick.hasSoundCard ? "检测到 ALSA 声卡" : "无 ALSA 声卡", stick.voiceEmergencyOnly ? "Voice: 仅紧急呼叫" : "Voice 信令就绪")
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

    private var advancedToolsCard: some View {
        DisclosureGroup(isExpanded: $showAdvancedTools) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本地 4G SOCKS5 分流代理（via ADB Forward）")
                            .font(.subheadline.weight(.medium))
                        Text("日常已走免驱 CDC NCM 网卡，通常无需开启；仅在需要给本机代理软件单独指定 4G IP 出口或 ADB-only 应急时使用。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { stick.socks5Running },
                        set: { _ in store.toggleSOCKS5Proxy(for: stick.id) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                if stick.socks5Running {
                    HStack(spacing: 10) {
                        Label("socks5://127.0.0.1:\(String(stick.socks5Port))", systemImage: "checkmark.seal.fill")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.green)
                        Spacer()
                        Button("复制代理地址") {
                            store.copyToClipboard("socks5://127.0.0.1:\(stick.socks5Port)", label: "已复制 SOCKS5 地址")
                        }
                        .controlSize(.small)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.green.opacity(0.08)))
                }
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Text("高级工具（本地 SOCKS5 代理）")
                    .font(.headline)
                if stick.socks5Running {
                    Text("运行中 :\(String(stick.socks5Port))")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.green.opacity(0.16)))
                        .foregroundStyle(.green)
                }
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

    private func syncDrafts() {
        webhookURLDraft = stick.webhookURL
        webhookKindDraft = stick.webhookKind.isEmpty ? "bark" : stick.webhookKind
        autoCleanDraft = stick.autoCleanSIMSlots
        if !stick.currentBands.isEmpty {
            let lte = stick.currentBands.filter { $0.hasPrefix("eutran-") }
            if !lte.isEmpty { selectedBands = Set(lte) }
        }
        if !stick.allowedMode.isEmpty {
            lock4GOnly = (stick.allowedMode.contains("allowed: 4g;") && !stick.allowedMode.contains("3g"))
        }
    }
}
