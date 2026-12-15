import Charts
import SwiftUI

extension LabDiagnosticsView {
    // MARK: - 5. Maintenance & Security

    var maintenanceCard: some View {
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
        .cardStyle()
    }

    // MARK: - 8. Collapsible Service, Diagnostics, SOCKS5, Logs

    var serviceManagementCard: some View {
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
        .cardStyle()
    }
}
