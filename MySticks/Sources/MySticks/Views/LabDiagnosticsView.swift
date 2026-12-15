import Charts
import SwiftUI

struct LabDiagnosticsView: View {
    @State private var confirmUninstall = false
    @Bindable var store: StickStore
    let stick: StickDevice

    @State private var pinDraft: String = ""
    @State private var webhookFilterDraft = ""
    @State private var webhookURLDraft: String = ""
    @State private var webhookKindDraft: String = "bark"
    @State private var autoCleanDraft: Bool = false
    @State private var lpaCodeDraft: String = ""
    @State private var lpaConfirmDraft: String = ""
    @State private var revealSensitiveIdentity: Bool = false
    @State private var selectedBands: Set<String> = []
    @State private var lock4GOnly: Bool = false
    @State private var confirmReboot: Bool = false
    @State private var showServiceSection: Bool = false
    @State private var showDiagnosticsSection: Bool = false
    @State private var showAdvancedTools: Bool = false
    @State private var showEventLog: Bool = false

    private var availableBandTokens: [String] {
        let mapped = stick.supportedBands.compactMap { raw -> String? in
            let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if cleaned.hasPrefix("B") {
                return "eutran-" + cleaned.dropFirst()
            }
            if cleaned.lowercased().hasPrefix("eutran-") {
                return cleaned.lowercased()
            }
            return nil
        }
        let unique = Array(Set(mapped)).sorted { a, b in
            let na = Int(a.replacingOccurrences(of: "eutran-", with: "")) ?? 999
            let nb = Int(b.replacingOccurrences(of: "eutran-", with: "")) ?? 999
            return na < nb
        }
        return unique.isEmpty ? ["eutran-1", "eutran-3", "eutran-5"] : unique
    }

    private var isBandRestricted: Bool {
        !selectedBands.isEmpty && selectedBands.count < availableBandTokens.count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                simIdentityCard
                rfDetailCard
                dailyTrafficHistoryCard
                radioAndHardwareCard
                maintenanceCard
                smsWebhookCard
                euiccCard
                serviceManagementCard
                liveProbeCard
                advancedToolsCard
                eventLogCard
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncDrafts() }
        .onChange(of: stick.id) { _, _ in syncDrafts() }
        .onChange(of: stick.webhookURL) { _, _ in syncDrafts() }
        .onChange(of: stick.webhookFilter) { _, _ in syncDrafts() }
    }

    // MARK: - 1. Device & SIM Identity

    private var simIdentityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("设备与 SIM")
                    .font(.headline)
                Spacer()
                Button {
                    revealSensitiveIdentity.toggle()
                } label: {
                    Label(revealSensitiveIdentity ? "隐藏" : "显示完整号码", systemImage: revealSensitiveIdentity ? "eye.slash" : "eye")
                }
                .controlSize(.small)
            }

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 10
            ) {
                identityCell("本机号码", raw: stick.ownNumber, subtitle: stick.simOperatorName.isEmpty ? stick.carrier : stick.simOperatorName, keepPrefix: 5, keepSuffix: 3)
                identityCell("IMEI", raw: stick.imei, subtitle: stick.modemRevision, keepPrefix: 6, keepSuffix: 3)
                identityCell("ICCID", raw: stick.iccid, subtitle: stick.activeSIMSlot == 1 ? "外置卡槽" : "板载贴片卡", keepPrefix: 6, keepSuffix: 4)
                identityCell("IMSI", raw: stick.imsi, subtitle: stick.operatorCode.isEmpty ? "运营商识别码" : "PLMN \(stick.operatorCode)", keepPrefix: 5, keepSuffix: 3)
                identityCell("蜂窝 IP", raw: stick.ipAddress, subtitle: "APN \(stick.apn)", keepPrefix: 7, keepSuffix: 3)
                identityCell("硬件标识", raw: stick.boardID, subtitle: stick.adbSerial ?? "—", keepPrefix: 4, keepSuffix: 4)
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
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
    }

    // MARK: - 2. RF & Cell Telemetry

    private var rfDetailCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("蜂窝信号与基站")
                    .font(.headline)
                Spacer()
                Button("复制摘要") {
                    let summary = """
                    \(stick.label) (\(stick.nickname))
                    OS: \(stick.firmwareVersion) | Kernel: \(stick.kernelVersion)
                    Modem: \(stick.modemRevision) | State: \(stick.modemState) (\(stick.registrationState))
                    Band: \(stick.rf.band) (EARFCN \(stick.earfcn)) | RSRP \(stick.rf.rsrp) dBm / RSRQ \(stick.rf.rsrq) dB / SINR \(String(format: "%.1f", stick.rf.sinr)) dB
                    Cell: PCI \(stick.rf.pci) | CID \(stick.rf.cellID) | TAC \(stick.tac)
                    USB: \(stick.activeUSBFunctions.joined(separator: ", "))
                    """
                    store.copyToClipboard(summary, label: "已复制摘要")
                }
                .controlSize(.small)
            }

            LazyVGrid(
                columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())],
                spacing: 10
            ) {
                metricCell("驻留频段", stick.isSIMMissing ? "无卡" : stick.rf.band, stick.earfcn > 0 ? "EARFCN \(stick.earfcn)" : stick.supportedBands.joined(separator: "/"))
                metricCell("RSRP / RSRQ", stick.isSIMMissing ? "无卡" : "\(stick.rf.rsrp) dBm / \(stick.rf.rsrq) dB", "SINR \(String(format: "%.1f", stick.rf.sinr)) dB · \(stick.rf.qualityLabel)")
                metricCell("小区信息", stick.isSIMMissing ? "—" : "PCI \(stick.rf.pci) · \(stick.rf.cellID)", stick.tac.isEmpty ? stick.modemState : "TAC \(stick.tac)")
                metricCell("网络注册", stick.registrationLabel, stick.operatorCode.isEmpty ? stick.carrier : "\(stick.carrier) · \(stick.operatorCode)")
                metricCell("供电与 USB", stick.powerSourceLabel, stick.activeUSBFunctions.isEmpty ? stick.usbProtocol.displayName : stick.activeUSBFunctions.joined(separator: " + "))
                metricCell("系统资源", "\(stick.memoryUsedMB) / \(stick.memoryTotalMB) MB", "存储 \(stick.diskSummary)")
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    // MARK: - 3. Daily Traffic History

    private var dailyTrafficHistoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("历史流量")
                        .font(.headline)
                    Text("本月 \(StickDevice.formatDataAmount(gb: stick.monthlyUsedGB)) · 今日 \(StickDevice.formatDataAmount(mb: stick.todayUsedMB)) · 本次开机 \(StickDevice.formatDataAmount(mb: stick.sessionUsedMB))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(role: .destructive) {
                    store.resetMonthlyTraffic(for: stick.id)
                } label: {
                    Text("清零本月")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
            }

            if stick.dailyTraffic.isEmpty {
                Text("暂无按日记录，产生蜂窝流量后将自动保留近 30 天用量。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 10)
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
                .frame(height: 125)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    // MARK: - 4. RF & Hardware Controls

    private var radioAndHardwareCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("射频与硬件")
                    .font(.headline)
                Spacer()
                if !stick.allowedMode.isEmpty {
                    Text(stick.allowedMode)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Toggle("仅使用 4G（不回落 3G / 2G）", isOn: $lock4GOnly)
                    .toggleStyle(.switch)
                    .font(.subheadline)

                HStack(spacing: 8) {
                    Text("LTE 频段")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(availableBandTokens, id: \.self) { band in
                        let label = band.replacingOccurrences(of: "eutran-", with: "B")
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
                                .padding(.vertical, 4)
                                .background(Capsule().fill(isOn ? Color.blue.opacity(0.16) : Color.primary.opacity(0.05)))
                                .foregroundStyle(isOn ? .blue : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    Button("自动（全频段）") {
                        selectedBands = Set(availableBandTokens)
                        lock4GOnly = false
                        store.applyRadioPolicy(allowedMode: "2g|3g|4g", bands: ["any"], for: stick.id)
                    }
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || store.isBusyAction)

                    Button("应用") {
                        let mode = lock4GOnly ? "4g" : "2g|3g|4g"
                        store.applyRadioPolicy(allowedMode: mode, bands: Array(selectedBands).sorted(), for: stick.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || selectedBands.isEmpty || store.isBusyAction)
                }

                if isBandRestricted || lock4GOnly {
                    Label("锁纯 4G 会禁用 3G/2G 语音回落（可能影响来电接通），跨省或境外出行建议恢复「自动（全频段）」。", systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

            Toggle(isOn: Binding(
                get: { stick.ledsMuted },
                set: { _ in store.toggleLEDsMuted(for: stick.id) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("夜间熄灯")
                        .font(.subheadline)
                    Text("关闭机身指示灯；关闭此选项后恢复出厂闪烁状态。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)
            .disabled(!stick.isLiveHardware)

            Divider()

            HStack(spacing: 10) {
                Button {
                    store.softResetModem(for: stick.id)
                } label: {
                    Label("重置基带", systemImage: "antenna.radiowaves.left.and.right.circle")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)

                Button(role: .destructive) {
                    confirmReboot = true
                } label: {
                    Label("重启设备", systemImage: "restart.circle")
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
                .confirmationDialog("重启 \(stick.label)？", isPresented: $confirmReboot) {
                    Button("重启", role: .destructive) {
                        store.rebootStick(for: stick.id)
                    }
                    Button("取消", role: .cancel) {}
                }

                Spacer()
                Text("重启前会自动保存当前流量统计。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    // MARK: - 5. Maintenance & Security

    private var maintenanceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("维护与安全")
                    .font(.headline)
                Spacer()
                if stick.sshWeakPasswordWarn {
                    Label("SSH 允许 root 密码登录", systemImage: "exclamationmark.triangle.fill")
                        .help("热点用户可尝试用 root 密码登录并绕开网页 PIN。建议改用密钥登录，或在 sshd 中关闭 root 密码登录。")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                } else {
                    Label("时钟已同步", systemImage: "clock.badge.checkmark")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 12) {
                Image(systemName: stick.backupStatus.isBackedUp ? "checkmark.shield.fill" : "shield")
                    .font(.title3)
                    .foregroundStyle(stick.backupStatus.isBackedUp ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("基带校准分区在线备份")
                        .font(.subheadline.weight(.medium))
                    Text(stick.backupStatus.isBackedUp
                         ? "已备份 \(stick.backupStatus.partitionCount) 个分区至本机 Application Support。"
                         : "建议备份 fsg / fsc / modemst 分区至本机。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if stick.backupStatus.isBackedUp {
                    Button("在访达中显示") { store.revealBackupFolder(for: stick.id) }
                        .controlSize(.small)
                }
                Button(stick.backupStatus.isBackedUp ? "重新备份" : "立即备份") {
                    store.backupModemPartitions(for: stick.id)
                }
                .buttonStyle(.borderedProminent)
                .tint(stick.backupStatus.isBackedUp ? .blue : .orange)
                .controlSize(.small)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
            }
            .padding(11)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

            Toggle(isOn: Binding(
                get: { stick.flashGuardEnabled },
                set: { _ in store.toggleFlashGuard(for: stick.id) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("系统日志仅写内存")
                        .font(.subheadline)
                    Text("减少长期运行时的 eMMC 写入磨损。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.switch)

            Divider()

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("热点管理页 PIN")
                        .font(.subheadline)
                    Text("当前 PIN  \(stick.webPIN.isEmpty ? "—" : stick.webPIN)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !stick.webPIN.isEmpty {
                    Button("复制") { store.copyToClipboard(stick.webPIN, label: "已复制 PIN") }
                        .controlSize(.small)
                }
                TextField("4–16 位新 PIN", text: $pinDraft)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 118)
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

    // MARK: - 6. SMS Forwarding

    private var smsWebhookCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("短信转发")
                    .font(.headline)
                Spacer()
                Text("已归档 \(stick.smsArchiveCount) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Picker("类型", selection: $webhookKindDraft) {
                    Text("Bark").tag("bark")
                    Text("JSON POST").tag("json")
                }
                .labelsHidden()
                .frame(width: 108)

                SecureField("Webhook URL", text: $webhookURLDraft)
                    .textFieldStyle(.roundedBorder)

                Button("保存") {
                    store.saveWebhook(url: webhookURLDraft, kind: webhookKindDraft, filter: webhookFilterDraft, autoClean: autoCleanDraft, for: stick.id)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!stick.isLiveHardware)
            }

            TextField("转发过滤条件，留空转发全部", text:$webhookFilterDraft)
            Text("用逗号分隔，命中任一条件即转发。otp 仅匹配验证码，from=10010 匹配发件人，也可直接写正文关键词。").font(.caption).foregroundStyle(.secondary)
            Toggle("归档后自动清理 SIM 卡旧短信，防止容量写满", isOn: $autoCleanDraft)
                .toggleStyle(.switch)
                .font(.caption)
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    // MARK: - 7. eUICC

    private var euiccCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    Text("eUICC / eSIM")
                        .font(.headline)
                    Text(stick.lpacInstalled ? "lpac 就绪" : "未安装 lpac")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(stick.lpacInstalled ? Color.green.opacity(0.14) : Color.secondary.opacity(0.12)))
                        .foregroundStyle(stick.lpacInstalled ? .green : .secondary)
                }
                Spacer()
                Button("检查") {
                    store.refreshEUICCInfo(for: stick.id)
                }
                .controlSize(.small)
                .disabled(!stick.isLiveHardware)
            }

            Text(stick.euiccMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            if stick.lpacInstalled {
                HStack(spacing: 8) {
                    TextField("LPA:1$SM-DP+$MatchingID", text: $lpaCodeDraft)
                        .textFieldStyle(.roundedBorder)
                    SecureField(EUICCActivation.needsConfirmation(lpaCodeDraft) ? "确认码（必填）" : "确认码（如有）", text: $lpaConfirmDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 130)
                    Button("下载配置") {
                        store.downloadEUICCProfile(activationCode: lpaCodeDraft, confirmationCode: lpaConfirmDraft, for: stick.id)
                        lpaConfirmDraft = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!lpaCodeDraft.hasPrefix("LPA:1$") || (EUICCActivation.needsConfirmation(lpaCodeDraft) && lpaConfirmDraft.isEmpty))
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    // MARK: - 8. Collapsible Service, Diagnostics, SOCKS5, Logs

    private var serviceManagementCard: some View {
        DisclosureGroup(isExpanded: $showServiceSection) {
            VStack(alignment: .leading, spacing: 12) {
                if let bundled = store.bundledAgentManifest {
                    Text("应用内置 v\(bundled.agentVersion) · 程序 \(bundled.sha256.prefix(10)) · 设备运行 \(stick.installedAgentSHA.isEmpty ? "未确认" : String(stick.installedAgentSHA.prefix(10)))")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                if let reason = stick.agentSyncState.detail {
                    Text(reason).foregroundStyle(.orange).font(.caption).textSelection(.enabled)
                }
                HStack(spacing: 10) {
                    Button(stick.agentSyncState.needsAction ? "安装 / 更新服务" : "重新核验") {
                        store.deployOrUpgradeAgent(for: stick.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!stick.isConnected || !stick.isLiveHardware || store.isBusyAction || stick.trialUntil != 0 || (stick.agentSyncState.detail != nil && !stick.agentSyncState.needsAction))

                    Button("卸载服务", role: .destructive) {
                        confirmUninstall = true
                    }
                    .confirmationDialog("仅卸载这只棒的管理服务？", isPresented: $confirmUninstall) {
                        Button("卸载并停止自动安装", role: .destructive) { store.uninstallAgent(for: stick.id) }
                    } message: {
                        Text("保留短信、流量、PIN、隧道配置和自定义脚本。管理网页和自动恢复将停止。")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || stick.installedAgentSHA.isEmpty || store.isBusyAction)

                    Spacer()

                    Toggle("接入时自动更新", isOn: $store.autoSyncAgentOnPlug)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.caption)
                }
            }
            .padding(.top, 10)
        } label: {
            HStack {
                Text("设备服务 (stickd)")
                    .font(.headline)
                Spacer()
                Text(stick.agentSyncState.badgeText)
                    .font(.caption)
                    .foregroundStyle(stick.agentSyncState.needsAction ? .orange : .secondary)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var liveProbeCard: some View {
        DisclosureGroup(isExpanded: $showDiagnosticsSection) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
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
                            Label("运行", systemImage: "play.fill")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(store.isRunningDiagnostic)

                    Spacer()
                }

                ScrollView {
                    Text(store.diagnosticOutput)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(minHeight: 120, maxHeight: 210)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.04)))
            }
            .padding(.top, 10)
        } label: {
            Text("系统诊断")
                .font(.headline)
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var advancedToolsCard: some View {
        DisclosureGroup(isExpanded: $showAdvancedTools) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本地 SOCKS5 代理")
                            .font(.subheadline.weight(.medium))
                        Text("通过 ADB 转发提供独立 4G 出口，供第三方代理客户端按规则分流使用。")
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
                        Label("socks5://127.0.0.1:\(String(stick.socks5Port))", systemImage: "checkmark.circle.fill")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.green)
                        Spacer()
                        Button("复制地址") {
                            store.copyToClipboard("socks5://127.0.0.1:\(stick.socks5Port)", label: "已复制地址")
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
                Text("本地 SOCKS5 代理")
                    .font(.headline)
                if stick.socks5Running {
                    Text(":\(String(stick.socks5Port))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var eventLogCard: some View {
        DisclosureGroup(isExpanded: $showEventLog) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        store.revealAppLogs()
                    } label: {
                        Label("打开本机日志目录", systemImage: "folder")
                    }
                    .controlSize(.small)

                    Button {
                        store.fetchStickSystemLogs(for: stick.id)
                    } label: {
                        if store.isLoadingStickLogs {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("读取设备系统日志", systemImage: "doc.text.magnifyingglass")
                        }
                    }
                    .controlSize(.small)
                    .disabled(!stick.isLiveHardware || store.isLoadingStickLogs)

                    Spacer()
                    Text("~/Library/Logs/MySticks/mysticks.log")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(stick.logs) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            Text(entry.date, format: .dateTime.hour().minute().second())
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            Text(entry.level.rawValue)
                                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                                .foregroundStyle(entry.level.color)
                                .frame(width: 34, alignment: .leading)
                            Text(entry.message)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.035)))

                if !store.stickSystemLogsOutput.isEmpty {
                    ScrollView {
                        Text(store.stickSystemLogsOutput)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(minHeight: 140, maxHeight: 240)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.04)))
                }
            }
            .padding(.top, 10)
        } label: {
            HStack {
                Text("事件与系统日志")
                    .font(.headline)
                Spacer()
                Text("\(stick.logs.count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
    }

    private func syncDrafts() {
        webhookFilterDraft = stick.webhookFilter
        webhookURLDraft = stick.webhookURL
        webhookKindDraft = stick.webhookKind.isEmpty ? "bark" : stick.webhookKind
        autoCleanDraft = stick.autoCleanSIMSlots
        if !stick.currentBands.isEmpty {
            let lte = stick.currentBands.filter { $0.hasPrefix("eutran-") }
            if !lte.isEmpty { selectedBands = Set(lte) }
        }
        if selectedBands.isEmpty {
            selectedBands = Set(availableBandTokens)
        }
        if !stick.allowedMode.isEmpty {
            lock4GOnly = (stick.allowedMode.contains("allowed: 4g;") && !stick.allowedMode.contains("3g"))
        }
    }
}
