import Charts
import SwiftUI

extension DeviceView {
    // MARK: - 5. Maintenance & Security

    var securityCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("安全")
                .font(.headline)
            HStack(spacing: 10) {
                Image(systemName: stick.sshWeakPasswordWarn ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                    .foregroundStyle(stick.sshWeakPasswordWarn ? .orange : .green)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stick.sshWeakPasswordWarn ? "SSH 允许 root 密码登录" : "SSH 未发现 root 密码登录风险")
                        .font(.subheadline)
                    Text(stick.sshWeakPasswordWarn
                         ? "热点用户可尝试用 root 密码登录并绕开网页 PIN。建议改用密钥登录，或在 sshd 中关闭 root 密码登录。"
                         : "网页与 API 由 PIN 和设备令牌保护。网页 PIN 在「网络 → Wi-Fi」中设置。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if stick.supports("auth.rotate") {
                HStack(spacing: 10) {
                    Image(systemName: "key.horizontal")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("设备令牌")
                            .font(.subheadline)
                        Text("Mac 经 USB 访问设备时使用。怀疑泄露时重置，其他 Mac 需重新经数据线连接一次。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    DangerButton(title: "重置令牌", icon: "arrow.triangle.2.circlepath",
                                 question: "重置 \(stick.label) 的设备令牌？", confirm: "重置",
                                 message: "旧令牌立即失效。这台 Mac 会自动保存新令牌。",
                                 disabled: !stick.isConnected || !stick.isLiveHardware || store.isBusyAction) {
                        store.rotateDeviceToken(for: stick.id)
                    }
                }
            }
            HStack(spacing: 10) {
                Image(systemName: abs(stick.systemTimeDriftSec) <= 5 ? "clock.badge.checkmark" : "clock.badge.exclamationmark")
                    .foregroundStyle(abs(stick.systemTimeDriftSec) <= 5 ? .green : .orange)
                Text("与 Mac 的时钟偏差 \(stick.systemTimeDriftSec) 秒")
                    .font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    var maintenanceCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("维护")
                .font(.headline)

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

            if stick.supports("lab.smart_heal") {
                Toggle(isOn: Binding(
                    get: { stick.smartHealEnabled },
                    set: { _ in store.toggleSmartHeal(for: stick.id) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("智能基带故障自愈")
                            .font(.subheadline)
                        let hist = stick.smartHealCount > 0
                            ? "累计已自愈 \(stick.smartHealCount) 次（最近：\(stick.lastSmartHealReason)）。"
                            : "仅在连续检测断流或通道卡死时阶梯恢复（每日深度重置 ≤3 次，不做盲目定时重启）。"
                        Text(hist)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .disabled(!stick.isLiveHardware || store.isBusyAction)
            }

            if stick.isConnected && (!stick.thermalZones.isEmpty || stick.watchdogActive || stick.hwButtonReady || stick.bamDmuxNoPM) {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    if !stick.thermalZones.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: stick.temperatureC >= 75 ? "thermometer.high" : "thermometer.medium")
                                .foregroundStyle(stick.temperatureC >= 75 ? .orange : .teal)
                            let ordered: [(String, String)] = [("modem", "基带"), ("cpu", "CPU"), ("gpu", "GPU"), ("pmic", "PMIC")]
                            let summary = ordered.compactMap { key, label -> String? in
                                guard let val = stick.thermalZones[key] else { return nil }
                                return String(format: "%@ %.1f°C", label, val)
                            }.joined(separator: "  ·  ")
                            Text(summary.isEmpty ? String(format: "机身温度 %.1f°C", stick.temperatureC) : summary)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(stick.temperatureC >= 75 ? .orange : .secondary)
                        }
                    }

                    HStack(spacing: 8) {
                        Image(systemName: stick.watchdogActive ? "checkmark.shield.fill" : "shield.slash")
                            .foregroundStyle(stick.watchdogActive ? .green : .secondary)
                        Text(stick.watchdogActive
                             ? "硬件看门狗已启用（\(stick.watchdogTimeoutSec > 0 ? "\(stick.watchdogTimeoutSec)s" : "30s") 死机自动重启）"
                             : "硬件看门狗未启用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if stick.hwButtonReady {
                        HStack(spacing: 8) {
                            Image(systemName: "button.programmable")
                                .foregroundStyle(.blue)
                            Text("机身按键已接管：短按切熄灯 · 双击切回家全局 · 长按 2.5s 切热点")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if stick.bamDmuxNoPM {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.shield.fill")
                                .foregroundStyle(.teal)
                            Text("基带通道保活已生效（bam-dmux 禁止自动休眠，规避 6.12 内核偶发断流）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
            }
        }
        .cardStyle()
    }

    var dangerZoneCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("危险操作", systemImage: "exclamationmark.octagon")
                .font(.headline)
                .foregroundStyle(.red)
            HStack(spacing: 10) {
                DangerButton(title: "重置基带", icon: "antenna.radiowaves.left.and.right.circle",
                             question: "重置 \(stick.label) 的基带？", confirm: "重置",
                             message: "蜂窝连接会中断约 30 秒，正在进行的通话会挂断。",
                             disabled: !stick.isLiveHardware || store.isBusyAction) {
                    store.softResetModem(for: stick.id)
                }
                DangerButton(title: "重启设备", icon: "restart.circle",
                             question: "重启 \(stick.label)？", confirm: "重启",
                             message: "重启前会自动保存当前流量统计。",
                             disabled: !stick.isLiveHardware || store.isBusyAction) {
                    store.rebootStick(for: stick.id)
                }
                DangerButton(title: "卸载服务", icon: "trash",
                             question: "仅卸载这只棒的管理服务？", confirm: "卸载并停止自动安装",
                             message: "保留短信、流量、PIN、隧道配置和自定义脚本。管理网页和自动恢复将停止。",
                             disabled: !stick.isLiveHardware || stick.installedAgentSHA.isEmpty || store.isBusyAction) {
                    store.uninstallAgent(for: stick.id)
                }
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

                    Spacer()

                    Text(store.autoSyncAgentOnPlug ? "接入时自动更新：开" : "接入时自动更新：关")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SettingsLink { Text("更改…") }
                        .buttonStyle(.link)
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
