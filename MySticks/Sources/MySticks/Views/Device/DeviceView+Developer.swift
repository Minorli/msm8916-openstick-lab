import Charts
import SwiftUI

extension DeviceView {
    var liveProbeCard: some View {
        DisclosureGroup(isExpanded: $showDiagnosticsSection) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker(L("诊断项", "Preset"), selection: $store.selectedDiagnosticPreset) {
                        ForEach(DiagnosticPreset.allCases) { preset in
                            Text(preset.title).tag(preset)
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
                            Label(L("运行", "Run"), systemImage: "play.fill")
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
            Text(L("系统诊断", "Diagnostics"))
                .font(.headline)
        }
        .cardStyle()
    }

    var hardwareLabCard: some View {
        DisclosureGroup(isExpanded: $showHardwareLab) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("基于 Linux USB Gadget、nf_tables 与高通 QMI 扩展能力（除局域网快传支持热点 PIN 互传外，硬件与运维控制均仅限本机 Mac 经 USB ADB 触发）。切换 USB 复合功能时 USB 网卡会重连约 2–3 秒。",
                       "Powered by Linux USB Gadget, nf_tables, and Qualcomm QMI (all hardware/admin controls require Mac USB ADB; LAN Dropzone also works over PIN-protected hotspot HTTPS). Toggling USB composite gadgets briefly reconnects USB Ethernet for 2–3s."))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                // 1. USB HID Mouse & Keyboard Typer
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("USB 虚拟 HID 键鼠（防锁屏 + 硬件键盘输入）", "USB HID Mouse & Keyboard (Keep-Awake + Typer)"))
                                .font(.subheadline.weight(.medium))
                            Text(L("单端点复合加载免驱虚拟鼠标与标准键盘，支持防锁屏微移与无剪贴板环境硬件键入。",
                                   "Single-endpoint driverless HID mouse + keyboard for keep-awake jiggling and clipboard-free typing."))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { stick.usbHIDActive },
                            set: { target in
                                store.setLabUSBGadget(hid: target, massStorage: stick.usbMassStorageActive, readOnly: stick.usbMassStorageRO, sizeMB: stick.usbDriveSizeMB, acm: stick.usbACMActive, for: stick.id)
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
                                Label(L("微移测试 (±1px)", "Test Jiggle (±1px)"), systemImage: "cursorarrow.motionlines")
                            }
                            .controlSize(.small)
                            .disabled(store.isBusyAction)

                            Divider().frame(height: 16)

                            Toggle(L("自动防锁屏（每 45 秒微移）", "Keep-Awake Jiggler (45s)"), isOn: Binding(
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

                        if stick.supports("lab.hid_keyboard") {
                            HStack(spacing: 8) {
                                TextField(L("输入 ASCII 命令或文本（通过硬件键盘敲入宿主机）", "ASCII command or text to type as hardware keyboard"), text: $hidTypeDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption.monospaced())
                                Toggle(L("附带回车", "Enter"), isOn: $hidTypeEnter)
                                    .controlSize(.small)
                                Button(L("硬件键入", "Type")) {
                                    let text = hidTypeDraft
                                    hidTypeDraft = ""
                                    store.typeHIDText(text, pressEnter: hidTypeEnter, for: stick.id)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled((hidTypeDraft.isEmpty && !hidTypeEnter) || store.isBusyAction)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.indigo.opacity(0.06)))
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

                // 2. USB Mass Storage (Configurable Sparse FAT32)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("USB 应急 U 盘（稀疏 FAT32 · \(stick.usbDriveSizeMB) MB）", "USB Emergency Drive (Sparse FAT32 · \(stick.usbDriveSizeMB) MB)"))
                                .font(.subheadline.weight(.medium))
                            Text(L("卷标 OPENSTICK，按实际写入占用 eMMC（当前已占约 \(stick.usbDriveUsedMB) MB），自动保留 ≥1 GB 系统余量。",
                                   "Volume OPENSTICK. Sparse allocation uses only ~\(stick.usbDriveUsedMB) MB on eMMC and enforces ≥1 GB free headroom."))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { stick.usbMassStorageActive },
                            set: { target in
                                store.setLabUSBGadget(hid: stick.usbHIDActive, massStorage: target, readOnly: stick.usbMassStorageRO, sizeMB: driveSizeDraft, acm: stick.usbACMActive, for: stick.id)
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .disabled(!stick.isLiveHardware || !stick.supports("lab.mass_storage") || store.isBusyAction)
                    }

                    HStack(spacing: 10) {
                        Text(L("容量", "Size"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker(L("容量", "Size"), selection: $driveSizeDraft) {
                            Text("128 MB").tag(128)
                            Text("512 MB").tag(512)
                            Text("1 GB").tag(1024)
                            Text("2 GB").tag(2048)
                        }
                        .labelsHidden()
                        .frame(width: 96)
                        .disabled(stick.usbMassStorageActive || store.isBusyAction)

                        Button(L("重建/清空镜像", "Rebuild / Format")) {
                            store.rebuildUSBDrive(sizeMB: driveSizeDraft, for: stick.id)
                        }
                        .controlSize(.small)
                        .disabled(!stick.isLiveHardware || stick.usbMassStorageActive || store.isBusyAction)

                        Spacer()

                        if stick.usbMassStorageActive {
                            Button(stick.usbMassStorageRO ? L("切换为可读写", "Switch to Read-Write") : L("切换为只读", "Switch to Read-Only")) {
                                store.setLabUSBGadget(hid: stick.usbHIDActive, massStorage: true, readOnly: !stick.usbMassStorageRO, sizeMB: stick.usbDriveSizeMB, acm: stick.usbACMActive, for: stick.id)
                            }
                            .controlSize(.small)
                            .disabled(store.isBusyAction)
                        }
                    }

                    if stick.usbMassStorageActive {
                        HStack(spacing: 8) {
                            Image(systemName: stick.usbMassStorageRO ? "lock.doc" : "externaldrive.badge.checkmark")
                                .foregroundStyle(stick.usbMassStorageRO ? .teal : .orange)
                            Text(stick.usbMassStorageRO
                                 ? L("当前为只读挂载（插公用电脑防病毒篡改）", "Mounted Read-Only (tamper-safe on untrusted hosts)")
                                 : L("当前为可读写挂载（关闭开关或拔棒前请在访达推出）", "Mounted Read-Write (eject in Finder before disabling or unplugging)"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.teal.opacity(0.07)))
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

                // 3. USB Virtual Serial Rescue Console (ACM)
                if stick.supports("lab.acm_serial") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("USB 虚拟串口救砖口（usb_f_acm）", "USB Virtual Serial Console (usb_f_acm)"))
                                    .font(.subheadline.weight(.medium))
                                Text(L("复合暴露免驱串口（/dev/ttyGS0），网络或 SSH 异常时可通过 macOS 终端 screen /dev/cu.usbmodem* 115200 救急。",
                                       "Exposes a driverless rescue serial console (/dev/ttyGS0 → /dev/cu.usbmodem*) for recovery when SSH/network fails."))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { stick.usbACMActive },
                                set: { target in
                                    store.setLabUSBGadget(hid: stick.usbHIDActive, massStorage: stick.usbMassStorageActive, readOnly: stick.usbMassStorageRO, sizeMB: stick.usbDriveSizeMB, acm: target, for: stick.id)
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(!stick.isLiveHardware || store.isBusyAction)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
                }

                // 4. Carrier TTL Anti-Detection
                if stick.supports("lab.net_guard") {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("蜂窝出口 TTL 伪装（运营商热点反检测）", "Outbound TTL Spoofing (Anti-Tether Detection)"))
                                .font(.subheadline.weight(.medium))
                            Text(stick.nftAvailable
                                 ? L("经 nf_tables 统一改写 wwan0 出口 IPv4 TTL 与 IPv6 HopLimit；热点访客限速与拉黑请在「网络 → Wi-Fi」设置。",
                                     "Rewrites wwan0 outbound IPv4 TTL & IPv6 HopLimit via nf_tables. Guest speed limits & MAC blocks live in Network → Wi-Fi.")
                                 : L("需棒内安装 nftables 后生效。", "Requires nftables installed on the stick."))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Picker("TTL", selection: Binding(
                            get: { stick.ttlFixValue },
                            set: { store.setLabTTL($0, for: stick.id) }
                        )) {
                            Text(L("关闭", "Off")).tag(0)
                            Text(L("固定 65（推荐）", "Fix 65 (Best)")).tag(65)
                            Text(L("固定 64", "Fix 64")).tag(64)
                        }
                        .labelsHidden()
                        .frame(width: 132)
                        .disabled(!stick.isLiveHardware || !stick.nftAvailable || store.isBusyAction)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
                }

                // 5. Whitelist SMS Remote Commands
                if stick.supports("lab.sms_commands") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("白名单短信远程指令（离线带外运维）", "Whitelist SMS Remote Commands"))
                                    .font(.subheadline.weight(.medium))
                                Text(L("仅响应白名单手机号发来的 10 分钟内新短信，支持：#状态 · #重连回家 · #重置基带 · #热点开 · #热点关 · #重启 · #帮助。",
                                       "Executes fresh (<10m) SMS commands from whitelisted numbers only: #status · #wg · #modem · #wifi on/off · #reboot · #help."))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: $smsCmdEnabledDraft)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }
                        HStack(spacing: 8) {
                            TextField(L("白名单手机号（多个用逗号分隔）", "Whitelisted phone numbers (comma-separated)"), text: $smsCmdWhitelistDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                            TextField(L("前缀", "Prefix"), text: $smsCmdPrefixDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption.monospaced())
                                .frame(width: 56)
                            Button(L("保存", "Save")) {
                                let nums = smsCmdWhitelistDraft
                                    .components(separatedBy: CharacterSet(charactersIn: ",，\n "))
                                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                    .filter { !$0.isEmpty }
                                store.saveSMSCommandsConfig(
                                    SMSCommandConfigModel(enabled: smsCmdEnabledDraft, whitelist: nums, prefix: smsCmdPrefixDraft),
                                    for: stick.id
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!stick.isLiveHardware || store.isBusyAction)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
                }

                // 6. Zero-Cellular LAN Quick File Transfer (Dropzone)
                if stick.supports("lab.file_drop") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("零流量局域网快传（\(stick.dropzoneFileCount) 个文件）", "Zero-Cellular LAN Dropzone (\(stick.dropzoneFileCount) files)"))
                                    .font(.subheadline.weight(.medium))
                                let webAddr = stick.wifiIP.isEmpty || stick.wifiIP == "—" ? "10.42.0.1" : stick.wifiIP
                                Text(L("手机连热点打开 https://\(webAddr):17943/ →「更多 → 零流量快传」即可与 Mac 免 4G 流量互传文件（单文件上限 512 MB）。",
                                       "Open https://\(webAddr):17943/ → More → LAN Dropzone on your phone over hotspot to transfer files with Mac (0 cellular data, max 512 MB/file)."))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button {
                                store.refreshDropzoneFiles(for: stick.id)
                            } label: {
                                if store.isLoadingDropzone { ProgressView().controlSize(.small) }
                                else { Image(systemName: "arrow.clockwise") }
                            }
                            .controlSize(.small)
                            .disabled(!stick.isLiveHardware || store.isLoadingDropzone)

                            Button {
                                store.uploadDropzoneFileInteractive(for: stick.id)
                            } label: {
                                if store.isUploadingDropzone {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label(L("从 Mac 传文件", "Upload File"), systemImage: "square.and.arrow.up")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!stick.isLiveHardware || store.isUploadingDropzone)
                        }

                        if let list = store.dropzoneFiles[stick.id] {
                            if list.files.isEmpty {
                                Text(L("快传区暂无文件（设备可用空间 \(StickDevice.formatDataAmount(gb: Double(list.freeBytes) / 1_073_741_824.0))）。",
                                       "No files in Dropzone (\(StickDevice.formatDataAmount(gb: Double(list.freeBytes) / 1_073_741_824.0)) free on stick)."))
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            } else {
                                VStack(spacing: 5) {
                                    ForEach(list.files) { file in
                                        HStack(spacing: 8) {
                                            Image(systemName: "doc")
                                                .foregroundStyle(.secondary)
                                            Text(file.name)
                                                .font(.caption)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(StickDevice.formatDataAmount(mb: Double(file.size) / 1_048_576.0))
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                            Button(L("下载", "Download")) {
                                                store.downloadDropzoneFileToDownloads(name: file.name, for: stick.id)
                                            }
                                            .controlSize(.mini)
                                            Button(L("删除", "Delete")) {
                                                store.deleteDropzoneFile(name: file.name, for: stick.id)
                                            }
                                            .controlSize(.mini)
                                            .tint(.red)
                                        }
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

                // 7. QMI Cell Location & Neighbor Probe
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("蜂窝基站与邻区探测（QMI）", "Cellular Tower & Neighbor Probe (QMI)"))
                                .font(.subheadline.weight(.medium))
                            Text(L("读取服务小区 TAC / Global Cell ID / EARFCN 与同频/异频邻区场强，辅助摆位与频段选择（频段锁在「网络 → 射频与频段」）。",
                                   "Reads serving cell TAC / Global Cell ID / EARFCN and intra/inter-frequency neighbors (Band Lock is in Network → Cellular)."))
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
                                Label(L("立即探测", "Probe Now"), systemImage: "dot.radiowaves.left.and.right")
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
                            if !report.locEngineLock.isEmpty { Text(L("GNSS 锁 \(report.locEngineLock)", "GNSS Lock \(report.locEngineLock)")) }
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                        if !report.neighbors.isEmpty {
                            VStack(spacing: 4) {
                                HStack {
                                    Text(L("类型", "Scope")).frame(width: 72, alignment: .leading)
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
                                            .frame(width: 72, alignment: .leading)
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
            .onAppear {
                driveSizeDraft = [128, 512, 1024, 2048].contains(stick.usbDriveSizeMB) ? stick.usbDriveSizeMB : 512
                if stick.isLiveHardware && smsCmdLoadedStickID != stick.id {
                    smsCmdLoadedStickID = stick.id
                    store.loadSMSCommandsConfig(for: stick.id)
                    store.refreshDropzoneFiles(for: stick.id)
                }
            }
            .onChange(of: store.smsCommandConfigs[stick.id]) { _, cfg in
                guard let cfg else { return }
                smsCmdEnabledDraft = cfg.enabled
                smsCmdWhitelistDraft = cfg.whitelist.joined(separator: ", ")
                smsCmdPrefixDraft = cfg.prefix.isEmpty ? "#" : cfg.prefix
            }
        } label: {
            HStack(spacing: 8) {
                Text(L("硬件实验箱", "Hardware Lab"))
                    .font(.headline)
                let tags = [
                    stick.usbHIDActive ? "HID" : nil,
                    stick.usbMassStorageActive ? L("U 盘", "Drive") : nil,
                    stick.usbACMActive ? L("串口", "Serial") : nil,
                    stick.ttlFixValue > 0 ? "TTL \(stick.ttlFixValue)" : nil,
                    stick.smsCommandsEnabled ? L("短信指令", "SMS Cmd") : nil,
                ].compactMap { $0 }
                if !tags.isEmpty {
                    Text(tags.joined(separator: " · "))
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
                        Text(L("本地 SOCKS5 代理", "Local SOCKS5 Proxy"))
                            .font(.subheadline.weight(.medium))
                        Text(L("通过 ADB 转发提供独立 4G 出口，供第三方代理客户端按规则分流使用。", "Exposes a dedicated 4G SOCKS5 proxy over ADB loopback for rule-based routing clients."))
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
                        Button(L("复制地址", "Copy URL")) {
                            store.copyToClipboard("socks5://127.0.0.1:\(stick.socks5Port)", label: L("已复制地址", "Copied URL"))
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
                Text(L("本地 SOCKS5 代理", "Local SOCKS5 Proxy"))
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
                        Label(L("打开本机日志目录", "Reveal Mac Logs"), systemImage: "folder")
                    }
                    .controlSize(.small)

                    Button {
                        store.fetchStickSystemLogs(for: stick.id)
                    } label: {
                        if store.isLoadingStickLogs {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(L("读取设备系统日志", "Fetch Stick Journal"), systemImage: "doc.text.magnifyingglass")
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
                Text(L("事件与系统日志", "Event & System Logs"))
                    .font(.headline)
                Spacer()
                Text(L("\(stick.logs.count) 条", "\(stick.logs.count) entries"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }
}
