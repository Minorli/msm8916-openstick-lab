import AppKit
import Foundation
import Observation
import SwiftUI

extension StickStore {
    func triggerADBRecovery(for id: String) {
        setUSBProtocol(.cdcNCM, for: id)
    }

    // MARK: - Embedded Agent Deploy / Upgrade / Uninstall

    func deployOrUpgradeAgent(for id: String) {
        guard !isBusyAction, !demoModeEnabled else { return }
        guard let payload = bundledPayload else {
            showToast(L("应用包内未找到嵌入的 stickd Agent 资源", "Bundled stickd agent payload not found"))
            return
        }
        guard let stick = sticks.first(where: { $0.id == id }),
              let serial = stick.adbSerial,
              stick.isLiveHardware,
              !demoModeEnabled else {
            showToast(L("请先插入真机棒子再部署 Agent", "Connect a physical stick before deploying stickd"))
            return
        }
        guard stick.trialUntil == 0 else { showToast(L("请先确认或回退网络试用", "Confirm or revert the active network trial first")); return }
        let target = payload.manifest
        autoSyncedBoardKeys.insert("\(stick.boardID)-\(target.effectiveBundleSHA)")
        updatingID = id
        updateStick(id) { $0.agentSyncState = .deploying(stage: L("正在核验应用包和设备", "Verifying bundle & device")) }
        isBusyAction = true
        appendLog(to: id, level: .info, message: "核验 stickd v\(target.agentVersion) 更新包")
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isBusyAction = false
                self.updatingID = nil
            }
            do {
                let port = self.bridge.localAgentPort(for: id, serial: serial)
                let before = try await self.bridge.probeStick(serial: serial)
                guard before.boardID == stick.boardID, before.label == id else {
                    throw ADBError.commandFailed("目标设备已变化，请重新连接")
                }
                let state = target.state(device: before.installedAgentManifest, active: before.agentServiceActive,
                    disk: before.agentDiskBinarySHA, running: before.agentRunningHealthSHA, version: before.agentRunningVersion)
                if let reason = state.detail { throw ADBError.commandFailed(reason) }
                if state.needsAction {
                    self.updateStick(id) { $0.agentSyncState = .deploying(stage: L("正在安装 stickd \(target.agentVersion)", "Installing stickd \(target.agentVersion)")) }
                    self.appendLog(to: id, level: .info, message: L("安装 stickd \(before.agentRunningVersion) → \(target.agentVersion)", "Installing stickd \(before.agentRunningVersion) → \(target.agentVersion)"))
                    self.diagnosticOutput = try await self.bridge.deployOrUpgradeAgent(serial: serial, boardID: stick.boardID,
                        payload: payload, localPort: port)
                } else {
                    await self.bridge.ensureAgentForward(serial: serial, localPort: port)
                }
                self.updateStick(id) { $0.agentSyncState = .deploying(stage: L("正在核对磁盘、运行版本和实时状态", "Verifying binary & live status")) }
                let after = try await self.bridge.probeStick(serial: serial)
                let verified = target.state(device: after.installedAgentManifest, active: after.agentServiceActive,
                    disk: after.agentDiskBinarySHA, running: after.agentRunningHealthSHA, version: after.agentRunningVersion)
                guard case .upToDate = verified, after.boardID == stick.boardID, after.label == id else {
                    throw ADBError.commandFailed("服务清单、磁盘与运行版本未完全匹配，请重新核验")
                }
                let (status, _) = try await self.httpClient.fetchStatus(for: id, localPort: port, boardID: stick.boardID)
                guard status.agentVersion == target.agentVersion && status.agentSHA256 == target.sha256 else {
                    throw ADBError.commandFailed("实时状态与本次更新版本不符")
                }
                self.configRead.remove(id)
                self.archiveRevision[id] = nil
                self.fullProbes[id] = Date()
                self.updateStick(id) { device in
                    device.agentSyncState = verified
                    device.installedAgentSHA = target.sha256
                    device.agentCapabilities = status.capabilities
                }
                UserDefaults.standard.removeObject(forKey: "mysticks.skip.\(stick.boardID)")
                self.appendLog(to: id, level: .ok, message: "stickd v\(target.agentVersion) 已核验，清单、磁盘、进程及实时状态一致")
                self.showToast(L("stickd \(target.agentVersion) 已核验", "stickd \(target.agentVersion) verified"))
                _ = await self.enrichFromStickdHTTP(stickID: id, localPort: port)
            } catch {
                self.fullProbes[id] = nil
                self.updateStick(id) { $0.agentSyncState = .failed(error.localizedDescription) }
                self.appendLog(to: id, level: .warn, message: "stickd 更新未完成。\(error.localizedDescription)")
                self.showToast(error.localizedDescription)
            }
        }
    }

    func uninstallAgent(for id: String) {
        guard let payload = bundledPayload,
              let stick = sticks.first(where: { $0.id == id }),
              let serial = stick.adbSerial,
              stick.isLiveHardware else {
            showToast(L("当前未连接真机棒子", "No physical stick connected"))
            return
        }
        guard !demoModeEnabled, !isBusyAction else { return }
        UserDefaults.standard.set(true, forKey: "mysticks.skip.\(stick.boardID)")
        runHardwareAction(stickID: id, label: L("卸载服务并保留数据", "Uninstall stickd (Keep Data)")) {
            let localPort = self.bridge.localAgentPort(for: id, serial: serial)
            _ = try await self.bridge.deployOrUpgradeAgent(serial: serial, boardID: stick.boardID, payload: payload, localPort: localPort, uninstall: true)
        }
    }

    func backupModemPartitions(for id: String) {
        guard !demoModeEnabled, !isBusyAction else { return }
        guard let stick = sticks.first(where: { $0.id == id }),
              let serial = stick.adbSerial,
              stick.isLiveHardware,
              let adbPath = bridge.findADBPath() else {
            showToast(L("请先连接真机棒子再执行基带在线备份", "Connect a physical stick to back up modem partitions"))
            return
        }
        let boardID = stick.boardID.isEmpty ? stick.label : stick.boardID
        isBusyAction = true
        appendLog(to: id, level: .info, message: "正在在线备份基带校准分区 (fsg/fsc/modemst1/modemst2) 至本机安全保险箱…")
        Task.detached { [weak self] in
            do {
                let status = try ModemBackupVault.performOnlineBackup(adbPath: adbPath, serial: serial, boardID: boardID)
                await MainActor.run {
                    guard let self else { return }
                    self.updateStick(id) { s in s.backupStatus = status }
                    self.appendLog(to: id, level: .ok, message: "基带在线备份完成（\(status.partitionCount) 个关键分区 + manifest.json，保存在 Application Support）")
                    self.showToast(L("基带校准分区已在线备份至本机保险箱", "Modem calibration partitions backed up locally"))
                    self.isBusyAction = false
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.appendLog(to: id, level: .warn, message: L("基带在线备份失败：\(error.localizedDescription)", "Modem backup failed: \(L10n.translateDynamic(error.localizedDescription))"))
                    self.showToast(L("备份失败：\(error.localizedDescription)", "Backup failed: \(L10n.translateDynamic(error.localizedDescription))"))
                    self.isBusyAction = false
                }
            }
        }
    }

    func revealBackupFolder(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }),
              let dir = stick.backupStatus.directoryURL else { return }
        NSWorkspace.shared.open(dir)
    }

    func rotateDeviceToken(for id: String) {
        guard !demoModeEnabled else { showToast(L("演示模式不会修改设备", "Demo Mode does not modify hardware")); return }
        runHardwareAction(stickID: id, label: L("重置设备令牌", "Rotate Device Token")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.rotateDeviceToken(for: id)
        }
    }

    func toggleFlashGuard(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.flashGuardEnabled
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? L("开启内存日志", "Enable RAM Journal") : L("关闭内存日志", "Disable RAM Journal")) {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setFlashGuard(enabled: target, for: id)
            }
        } else {
            updateStick(id) { s in s.flashGuardEnabled = target }
        }
    }

    func updateWebPIN(_ newPIN: String, for id: String) {
        let trimmed = newPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, trimmed.count <= 16 else {
            showToast(L("管理 PIN 需为 4~16 位", "Web Console PIN must be 4–16 characters"))
            return
        }
        runHardwareAction(stickID: id, label: L("更新热点 Web 管理台 PIN", "Update Web Console PIN")) {
            await self.ensureHTTPChannel(for: id)
            _ = try await self.httpClient.setWebPIN(trimmed, for: id)
        }
    }

    func setMonthlyQuota(_ gb: Double, for id: String) {
        guard !demoModeEnabled else { return }
        let clamped = max(1, min(1000, gb))
        UserDefaults.standard.set(clamped, forKey: "mysticks.quota.\(id)")
        updateStick(id) { s in s.monthlyLimitGB = clamped }
        showToast(L("已设置 \(id) 月流量套餐为 \(Int(clamped)) GB", "Set monthly quota for \(id) to \(Int(clamped)) GB"))
    }

    func resetMonthlyTraffic(for id: String) {
        runHardwareAction(stickID: id, label: L("清零本月流量统计", "Reset Monthly Traffic")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.resetMonthlyTraffic(for: id)
        }
    }

    func toggleLEDsMuted(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.ledsMuted
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? L("关闭指示灯", "Mute LEDs") : L("恢复指示灯", "Restore LEDs")) {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setLEDsMuted(target, for: id)
            }
        } else {
            updateStick(id) { s in s.ledsMuted = target }
        }
    }

    func softResetModem(for id: String) {
        runHardwareAction(stickID: id, label: L("重置基带", "Reset Modem")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.softResetModem(for: id)
        }
    }

    func rebootStick(for id: String) {
        runHardwareAction(stickID: id, label: L("重启设备", "Reboot Stick")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.rebootStick(for: id)
        }
    }

    // MARK: - Diagnostics

    func runDiagnostic(_ preset: DiagnosticPreset) {
        guard !demoModeEnabled else { return }
        selectedDiagnosticPreset = preset
        isRunningDiagnostic = true
        let serial = selectedStick.adbSerial
        Task { [weak self] in
            guard let self else { return }
            do {
                let out = try await self.bridge.runDiagnostic(serial: serial, preset: preset)
                self.diagnosticOutput = out.isEmpty ? "(无输出)" : out
                self.appendLog(to: self.selectedStickID, level: .ok, message: "诊断完成：\(preset.rawValue)")
            } catch {
                self.diagnosticOutput = "执行失败：\(error.localizedDescription)"
                self.appendLog(to: self.selectedStickID, level: .warn, message: "诊断失败：\(error.localizedDescription)")
            }
            self.isRunningDiagnostic = false
        }
    }

    func fetchStickSystemLogs(for id: String) {
        guard !demoModeEnabled else { return }
        isLoadingStickLogs = true
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                let out = try await self.httpClient.fetchSystemLogs(for: id)
                self.stickSystemLogsOutput = out.isEmpty ? "(无日志)" : out
            } catch {
                self.stickSystemLogsOutput = "读取棒内日志失败：\(error.localizedDescription)"
            }
            self.isLoadingStickLogs = false
        }
    }

    // MARK: - Hardware Lab (USB HID / Mass Storage / ACM / Net Guard / SMS Commands / Dropzone / QMI Cell)

    func setLabUSBGadget(hid: Bool, massStorage: Bool, readOnly: Bool, sizeMB: Int? = nil, acm: Bool? = nil, for id: String) {
        guard !demoModeEnabled else { showToast(L("演示模式不会修改 USB 设备", "Demo Mode does not modify USB gadgets")); return }
        let stick = sticks.first(where: { $0.id == id })
        let finalSize = sizeMB ?? stick?.usbDriveSizeMB ?? 512
        let finalACM = acm ?? stick?.usbACMActive ?? false
        let parts = [
            hid ? L("HID 键鼠", "HID Mouse+KB") : nil,
            massStorage ? L("\(finalSize)MB \(readOnly ? "只读" : "可写") U 盘", "\(finalSize)MB \(readOnly ? "RO" : "RW") Drive") : nil,
            finalACM ? L("虚拟串口", "ACM Serial") : nil,
        ].compactMap { $0 }
        let label = parts.isEmpty ? L("恢复纯净 USB 网卡模式", "Restore Pure USB NIC") : L("启用复合 USB：\(parts.joined(separator: " + "))", "Enable Composite USB: \(parts.joined(separator: " + "))")
        runHardwareAction(stickID: id, label: label) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setLabUSBGadget(hid: hid, massStorage: massStorage, readOnly: readOnly, sizeMB: finalSize, acm: finalACM, for: id)
        }
    }

    func rebuildUSBDrive(sizeMB: Int, for id: String) {
        guard !demoModeEnabled else { showToast(L("演示模式不会修改镜像", "Demo Mode does not modify images")); return }
        runHardwareAction(stickID: id, label: L("重建 \(sizeMB) MB FAT32 应急 U 盘", "Rebuild \(sizeMB) MB FAT32 USB Drive")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.rebuildUSBDrive(sizeMB: sizeMB, for: id)
        }
    }

    func jiggleHIDOnce(for id: String) {
        guard !demoModeEnabled else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.jiggleHID(for: id)
                self.appendLog(to: id, level: .ok, message: L("已向宿主机发送一次 1px HID 光标微移", "Sent 1px USB HID cursor jiggle"))
                self.showToast(L("已发送一次 HID 光标微移", "Sent USB HID cursor jiggle"))
            } catch {
                self.appendLog(to: id, level: .warn, message: L("HID 微移失败：\(error.localizedDescription)", "HID jiggle failed: \(L10n.translateDynamic(error.localizedDescription))"))
                self.showToast(error.localizedDescription)
            }
        }
    }

    func toggleHIDJiggler(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.hidJigglerActive
        guard !demoModeEnabled else {
            updateStick(id) { $0.hidJigglerActive = target }
            return
        }
        runHardwareAction(stickID: id, label: target ? L("开启自动防锁屏微移（45s）", "Enable Auto Keep-Awake (45s)") : L("关闭自动防锁屏微移", "Disable Auto Keep-Awake")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setHIDJiggler(enabled: target, for: id)
        }
    }

    func typeHIDText(_ text: String, pressEnter: Bool, for id: String) {
        guard !demoModeEnabled else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.typeHIDText(text, pressEnter: pressEnter, for: id)
                self.appendLog(to: id, level: .ok, message: L("已通过 USB 虚拟键盘键入 \(text.count) 个字符", "Typed \(text.count) chars via USB HID keyboard"))
                self.showToast(L("已完成硬件键盘输入", "Typed text via USB HID keyboard"))
            } catch {
                self.appendLog(to: id, level: .warn, message: L("HID 键盘输入失败：\(error.localizedDescription)", "HID typing failed: \(L10n.translateDynamic(error.localizedDescription))"))
                self.showToast(error.localizedDescription)
            }
        }
    }

    func setLabTTL(_ ttl: Int, for id: String) {
        guard !demoModeEnabled else { return }
        let label = ttl == 0 ? L("关闭出口 TTL 伪装", "Disable Outbound TTL Spoof") : L("设置蜂窝出口 TTL=\(ttl)", "Set Outbound TTL=\(ttl)")
        runHardwareAction(stickID: id, label: label) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setLabTTL(ttl, for: id)
        }
    }

    func setHotspotLimit(_ mbps: Int, for id: String) {
        guard !demoModeEnabled else { return }
        let label = mbps == 0 ? L("取消热点访客限速", "Remove Hotspot Speed Limit") : L("设置热点访客限速 \(mbps) Mbps", "Set Hotspot Cap to \(mbps) Mbps")
        runHardwareAction(stickID: id, label: label) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setHotspotGuard(limitMbps: mbps, for: id)
        }
    }

    func blockHotspotMAC(_ mac: String, for id: String) {
        guard !demoModeEnabled else { return }
        runHardwareAction(stickID: id, label: L("拉黑并踢出设备 \(mac)", "Block & Kick \(mac)")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setHotspotGuard(blockMAC: mac, for: id)
        }
    }

    func unblockHotspotMAC(_ mac: String, for id: String) {
        guard !demoModeEnabled else { return }
        runHardwareAction(stickID: id, label: L("解除拉黑 \(mac)", "Unblock \(mac)")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setHotspotGuard(unblockMAC: mac, for: id)
        }
    }

    func toggleSmartHeal(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.smartHealEnabled
        guard !demoModeEnabled else {
            updateStick(id) { $0.smartHealEnabled = target }
            return
        }
        runHardwareAction(stickID: id, label: target ? L("开启智能基带自愈", "Enable Smart Modem Self-Heal") : L("暂停智能基带自愈", "Pause Smart Modem Self-Heal")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setSmartHeal(enabled: target, for: id)
        }
    }

    func loadSMSCommandsConfig(for id: String) {
        guard !demoModeEnabled else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.ensureHTTPChannel(for: id)
            if let cfg = try? await self.httpClient.fetchSMSCommands(for: id) {
                self.smsCommandConfigs[id] = cfg
            }
        }
    }

    func saveSMSCommandsConfig(_ cfg: SMSCommandConfigModel, for id: String) {
        guard !demoModeEnabled else { return }
        runHardwareAction(stickID: id, label: cfg.enabled ? L("保存并开启白名单短信指令", "Enable SMS Remote Commands") : L("关闭白名单短信指令", "Disable SMS Remote Commands")) {
            await self.ensureHTTPChannel(for: id)
            let saved = try await self.httpClient.saveSMSCommands(cfg, for: id)
            await MainActor.run { self.smsCommandConfigs[id] = saved }
        }
    }

    func refreshDropzoneFiles(for id: String) {
        guard !demoModeEnabled else { return }
        isLoadingDropzone = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingDropzone = false }
            do {
                await self.ensureHTTPChannel(for: id)
                let list = try await self.httpClient.fetchDropzoneFiles(for: id)
                self.dropzoneFiles[id] = list
            } catch {
                self.showToast(L("读取快传列表失败：\(error.localizedDescription)", "Failed to list Dropzone: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }

    func uploadDropzoneFileInteractive(for id: String) {
        guard !demoModeEnabled, !isUploadingDropzone else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = L("传至棒内快传区", "Upload to Stick")
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }
        isUploadingDropzone = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isUploadingDropzone = false }
            do {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.uploadDropzoneFile(fileURL: fileURL, for: id)
                self.appendLog(to: id, level: .ok, message: L("零流量快传：已上传 \(fileURL.lastPathComponent)", "LAN Dropzone: uploaded \(fileURL.lastPathComponent)"))
                self.showToast(L("已上传 \(fileURL.lastPathComponent)", "Uploaded \(fileURL.lastPathComponent)"))
                self.refreshDropzoneFiles(for: id)
            } catch {
                self.appendLog(to: id, level: .warn, message: L("上传失败：\(error.localizedDescription)", "Upload failed: \(L10n.translateDynamic(error.localizedDescription))"))
                self.showToast(L("上传失败：\(error.localizedDescription)", "Upload failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }

    func downloadDropzoneFileToDownloads(name: String, for id: String) {
        guard !demoModeEnabled else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
        let dest = downloads.appendingPathComponent(name)
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.downloadDropzoneFile(name: name, to: dest, for: id)
                self.showToast(L("已保存至「下载/\(name)」", "Saved to Downloads/\(name)"))
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                self.showToast(L("下载失败：\(error.localizedDescription)", "Download failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }

    func deleteDropzoneFile(name: String, for id: String) {
        guard !demoModeEnabled else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.deleteDropzoneFile(name: name, for: id)
                self.showToast(L("已删除 \(name)", "Deleted \(name)"))
                self.refreshDropzoneFiles(for: id)
            } catch {
                self.showToast(L("删除失败：\(error.localizedDescription)", "Delete failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }

    func probeCellLocation(for id: String) {
        guard !demoModeEnabled else { return }
        isProbingCellLocation = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isProbingCellLocation = false }
            do {
                await self.ensureHTTPChannel(for: id)
                let report = try await self.httpClient.fetchCellLocation(for: id)
                self.cellLocation[id] = report
                self.appendLog(to: id, level: .ok, message: L("基站探测完成：\(report.band) PCI \(report.servingPCI)，共 \(report.neighbors.count) 个小区", "Cell probe complete: \(report.band) PCI \(report.servingPCI), \(report.neighbors.count) cells"))
            } catch {
                self.appendLog(to: id, level: .warn, message: L("基站探测失败：\(error.localizedDescription)", "Cell probe failed: \(L10n.translateDynamic(error.localizedDescription))"))
                self.showToast(L("基站探测失败：\(error.localizedDescription)", "Cell probe failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }
}
