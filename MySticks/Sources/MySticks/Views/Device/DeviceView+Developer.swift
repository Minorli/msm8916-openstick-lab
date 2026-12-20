import Charts
import SwiftUI

extension DeviceView {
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

    var hardwareLabCard: some View {
        DisclosureGroup(isExpanded: $showHardwareLab) {
            VStack(alignment: .leading, spacing: 14) {
                Text("基于 Linux USB Gadget 与高通 QMI 扩展能力（仅本机 Mac 经 USB ADB 可控，热点客户端无法访问）。切换 USB 复合功能时 USB 网卡会重连约 2–3 秒。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                // 1. USB HID Mouse & Auto-Jiggler
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("USB 虚拟 HID 防锁屏鼠标")
                                .font(.subheadline.weight(.medium))
                            Text("在当前 USB 网卡 + ADB 基础上复合加载 usb_f_hid，免驱动识别为标准鼠标。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { stick.usbHIDActive },
                            set: { target in
                                store.setLabUSBGadget(hid: target, massStorage: stick.usbMassStorageActive, readOnly: stick.usbMassStorageRO, for: stick.id)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(!stick.isLiveHardware || !stick.supports("lab.hid") || store.isBusyAction)
                    }

                    if stick.usbHIDActive {
                        HStack(spacing: 10) {
                            Button {
                                store.jiggleHIDOnce(for: stick.id)
                            } label: {
                                Label("微移测试 (±1px)", systemImage: "cursorarrow.motionlines")
                            }
                            .controlSize(.small)
                            .disabled(store.isBusyAction)

                            Divider().frame(height: 16)

                            Toggle("自动防锁屏（每 45 秒微移）", isOn: Binding(
                                get: { stick.hidJigglerActive },
                                set: { _ in store.toggleHIDJiggler(for: stick.id) }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(store.isBusyAction)

                            Spacer()
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.blue.opacity(0.06)))
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

                // 2. USB Mass Storage (16 MB FAT16 emergency drive)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("USB 应急 U 盘（16 MB FAT16）")
                                .font(.subheadline.weight(.medium))
                            Text("挂载棒内 /var/lib/mysticks/usb-drive.img（卷标 OPENSTICK），适合随身携带驱动或配置脚本。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { stick.usbMassStorageActive },
                            set: { target in
                                store.setLabUSBGadget(hid: stick.usbHIDActive, massStorage: target, readOnly: stick.usbMassStorageRO, for: stick.id)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(!stick.isLiveHardware || !stick.supports("lab.mass_storage") || store.isBusyAction)
                    }

                    if stick.usbMassStorageActive {
                        HStack(spacing: 10) {
                            Image(systemName: stick.usbMassStorageRO ? "lock.doc" : "externaldrive.badge.checkmark")
                                .foregroundStyle(stick.usbMassStorageRO ? .teal : .orange)
                            Text(stick.usbMassStorageRO ? "当前为只读挂载（安全防篡改）" : "当前为可读写挂载（拔出前请在访达推出）")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(stick.usbMassStorageRO ? "切换为可读写" : "切换为只读") {
                                store.setLabUSBGadget(hid: stick.usbHIDActive, massStorage: true, readOnly: !stick.usbMassStorageRO, for: stick.id)
                            }
                            .controlSize(.small)
                            .disabled(store.isBusyAction)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.teal.opacity(0.07)))
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

                // 3. QMI Cell Location & Neighbor Probe
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("蜂窝基站与邻区探测（QMI）")
                                .font(.subheadline.weight(.medium))
                            Text("读取服务小区 TAC / Global Cell ID / EARFCN 与同频/异频邻区场强，辅助摆位与频段选择。")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            store.probeCellLocation(for: stick.id)
                        } label: {
                            if store.isProbingCellLocation {
                                ProgressView().controlSize(.small)
                            } else {
                                Label("立即探测", systemImage: "dot.radiowaves.left.and.right")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(!stick.isLiveHardware || !stick.supports("lab.cell_location") || store.isProbingCellLocation)
                    }

                    if let report = store.cellLocation[stick.id] {
                        HStack(spacing: 12) {
                            Text("PLMN \(report.plmn.isEmpty ? "—" : report.plmn)")
                            Text("TAC \(report.tac.isEmpty ? "—" : report.tac)")
                            Text("CID \(report.globalCellID.isEmpty ? "—" : report.globalCellID)")
                            if !report.band.isEmpty { Text(report.band) }
                            if report.earfcn > 0 { Text("EARFCN \(report.earfcn)") }
                            if !report.locEngineLock.isEmpty { Text("GNSS 锁 \(report.locEngineLock)") }
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                        if !report.neighbors.isEmpty {
                            VStack(spacing: 4) {
                                HStack {
                                    Text("类型").frame(width: 68, alignment: .leading)
                                    Text("PCI").frame(width: 48, alignment: .trailing)
                                    Text("EARFCN").frame(width: 64, alignment: .trailing)
                                    Text("RSRP").frame(width: 64, alignment: .trailing)
                                    Text("RSRQ").frame(width: 60, alignment: .trailing)
                                    Text("RSSI").frame(width: 64, alignment: .trailing)
                                    Spacer()
                                }
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)

                                ForEach(report.neighbors) { cell in
                                    HStack {
                                        Text(cell.scopeLabel)
                                            .foregroundStyle(cell.scope == "serving" ? .blue : .secondary)
                                            .frame(width: 68, alignment: .leading)
                                        Text("\(cell.pci)").frame(width: 48, alignment: .trailing)
                                        Text(cell.earfcn.map { "\($0)" } ?? "—").frame(width: 64, alignment: .trailing)
                                        Text(String(format: "%.1f", cell.rsrp)).frame(width: 64, alignment: .trailing)
                                        Text(String(format: "%.1f", cell.rsrq)).frame(width: 60, alignment: .trailing)
                                        Text(String(format: "%.1f", cell.rssi)).frame(width: 64, alignment: .trailing)
                                        Spacer()
                                    }
                                    .font(.caption.monospacedDigit())
                                }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.035)))
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
            }
            .padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Text("硬件实验箱")
                    .font(.headline)
                if stick.usbHIDActive || stick.usbMassStorageActive {
                    let tags = [stick.usbHIDActive ? "HID" : nil, stick.usbMassStorageActive ? "U 盘" : nil].compactMap { $0 }.joined(separator: " · ")
                    Text(tags)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.teal)
                }
            }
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
