import Charts
import SwiftUI

extension LabDiagnosticsView {
    var liveProbeCard: some View {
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
        .cardStyle()
    }

    var advancedToolsCard: some View {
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
        .cardStyle()
    }

    var eventLogCard: some View {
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
        .cardStyle()
    }
}
