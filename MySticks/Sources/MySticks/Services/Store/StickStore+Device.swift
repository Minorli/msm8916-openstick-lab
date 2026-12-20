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
            showToast("应用包内未找到嵌入的 stickd Agent 资源")
            return
        }
        guard let stick = sticks.first(where: { $0.id == id }),
              let serial = stick.adbSerial,
              stick.isLiveHardware,
              !demoModeEnabled else {
            showToast("请先插入真机棒子再部署 Agent")
            return
        }
        guard stick.trialUntil == 0 else { showToast("请先确认或回退网络试用"); return }
        let target = payload.manifest
        autoSyncedBoardKeys.insert("\(stick.boardID)-\(target.effectiveBundleSHA)")
        updatingID = id
        updateStick(id) { $0.agentSyncState = .deploying(stage: "正在核验应用包和设备") }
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
                    self.updateStick(id) { $0.agentSyncState = .deploying(stage: "正在安装 stickd \(target.agentVersion)") }
                    self.appendLog(to: id, level: .info, message: "安装 stickd \(before.agentRunningVersion) → \(target.agentVersion)")
                    self.diagnosticOutput = try await self.bridge.deployOrUpgradeAgent(serial: serial, boardID: stick.boardID,
                        payload: payload, localPort: port)
                } else {
                    await self.bridge.ensureAgentForward(serial: serial, localPort: port)
                }
                self.updateStick(id) { $0.agentSyncState = .deploying(stage: "正在核对磁盘、运行版本和实时状态") }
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
                self.showToast("stickd \(target.agentVersion) 已核验")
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
            showToast("当前未连接真机棒子")
            return
        }
        guard !demoModeEnabled, !isBusyAction else { return }
        UserDefaults.standard.set(true, forKey: "mysticks.skip.\(stick.boardID)")
        runHardwareAction(stickID: id, label: "卸载服务并保留数据") {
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
            showToast("请先连接真机棒子再执行基带在线备份")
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
                    self.showToast("基带校准分区已在线备份至本机保险箱")
                    self.isBusyAction = false
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.appendLog(to: id, level: .warn, message: "基带在线备份失败：\(error.localizedDescription)")
                    self.showToast("备份失败：\(error.localizedDescription)")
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
        guard !demoModeEnabled else { showToast("演示模式不会修改设备"); return }
        runHardwareAction(stickID: id, label: "重置设备令牌") {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.rotateDeviceToken(for: id)
        }
    }

    func toggleFlashGuard(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.flashGuardEnabled
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启内存日志" : "关闭内存日志") {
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
            showToast("管理 PIN 需为 4~16 位")
            return
        }
        runHardwareAction(stickID: id, label: "更新热点 Web 管理台 PIN") {
            await self.ensureHTTPChannel(for: id)
            _ = try await self.httpClient.setWebPIN(trimmed, for: id)
        }
    }

    func setMonthlyQuota(_ gb: Double, for id: String) {
        guard !demoModeEnabled else { return }
        let clamped = max(1, min(1000, gb))
        UserDefaults.standard.set(clamped, forKey: "mysticks.quota.\(id)")
        updateStick(id) { s in s.monthlyLimitGB = clamped }
        showToast("已设置 \(id) 月流量套餐为 \(Int(clamped)) GB")
    }

    func resetMonthlyTraffic(for id: String) {
        runHardwareAction(stickID: id, label: "清零本月流量统计") {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.resetMonthlyTraffic(for: id)
        }
    }

    func toggleLEDsMuted(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.ledsMuted
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "关闭指示灯" : "恢复指示灯") {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setLEDsMuted(target, for: id)
            }
        } else {
            updateStick(id) { s in s.ledsMuted = target }
        }
    }

    func softResetModem(for id: String) {
        runHardwareAction(stickID: id, label: "重置基带") {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.softResetModem(for: id)
        }
    }

    func rebootStick(for id: String) {
        runHardwareAction(stickID: id, label: "重启设备") {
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
        guard !demoModeEnabled else { showToast("演示模式不会修改 USB 设备"); return }
        let stick = sticks.first(where: { $0.id == id })
        let finalSize = sizeMB ?? stick?.usbDriveSizeMB ?? 512
        let finalACM = acm ?? stick?.usbACMActive ?? false
        let parts = [
            hid ? "HID 键鼠" : nil,
            massStorage ? "\(finalSize)MB \(readOnly ? "只读" : "可写") U 盘" : nil,
            finalACM ? "虚拟串口" : nil,
        ].compactMap { $0 }
        let label = parts.isEmpty ? "恢复纯净 USB 网卡模式" : "启用复合 USB：\(parts.joined(separator: " + "))"
        runHardwareAction(stickID: id, label: label) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setLabUSBGadget(hid: hid, massStorage: massStorage, readOnly: readOnly, sizeMB: finalSize, acm: finalACM, for: id)
        }
    }

    func rebuildUSBDrive(sizeMB: Int, for id: String) {
        guard !demoModeEnabled else { showToast("演示模式不会修改镜像"); return }
        runHardwareAction(stickID: id, label: "重建 \(sizeMB) MB FAT32 应急 U 盘") {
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
                self.appendLog(to: id, level: .ok, message: "已向宿主机发送一次 1px HID 光标微移")
                self.showToast("已发送一次 HID 光标微移")
            } catch {
                self.appendLog(to: id, level: .warn, message: "HID 微移失败：\(error.localizedDescription)")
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
        runHardwareAction(stickID: id, label: target ? "开启自动防锁屏微移（45s）" : "关闭自动防锁屏微移") {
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
                self.appendLog(to: id, level: .ok, message: "已通过 USB 虚拟键盘键入 \(text.count) 个字符")
                self.showToast("已完成硬件键盘输入")
            } catch {
                self.appendLog(to: id, level: .warn, message: "HID 键盘输入失败：\(error.localizedDescription)")
                self.showToast(error.localizedDescription)
            }
        }
    }

    func setLabTTL(_ ttl: Int, for id: String) {
        guard !demoModeEnabled else { return }
        let label = ttl == 0 ? "关闭出口 TTL 伪装" : "设置蜂窝出口 TTL=\(ttl)"
        runHardwareAction(stickID: id, label: label) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setLabTTL(ttl, for: id)
        }
    }

    func setHotspotLimit(_ mbps: Int, for id: String) {
        guard !demoModeEnabled else { return }
        let label = mbps == 0 ? "取消热点访客限速" : "设置热点访客限速 \(mbps) Mbps"
        runHardwareAction(stickID: id, label: label) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setHotspotGuard(limitMbps: mbps, for: id)
        }
    }

    func blockHotspotMAC(_ mac: String, for id: String) {
        guard !demoModeEnabled else { return }
        runHardwareAction(stickID: id, label: "拉黑并踢出设备 \(mac)") {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setHotspotGuard(blockMAC: mac, for: id)
        }
    }

    func unblockHotspotMAC(_ mac: String, for id: String) {
        guard !demoModeEnabled else { return }
        runHardwareAction(stickID: id, label: "解除拉黑 \(mac)") {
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
        runHardwareAction(stickID: id, label: target ? "开启智能基带自愈" : "暂停智能基带自愈") {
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
        runHardwareAction(stickID: id, label: cfg.enabled ? "保存并开启白名单短信指令" : "关闭白名单短信指令") {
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
                self.showToast("读取快传列表失败：\(error.localizedDescription)")
            }
        }
    }

    func uploadDropzoneFileInteractive(for id: String) {
        guard !demoModeEnabled, !isUploadingDropzone else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "传至棒内快传区"
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }
        isUploadingDropzone = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.isUploadingDropzone = false }
            do {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.uploadDropzoneFile(fileURL: fileURL, for: id)
                self.appendLog(to: id, level: .ok, message: "零流量快传：已上传 \(fileURL.lastPathComponent)")
                self.showToast("已上传 \(fileURL.lastPathComponent)")
                self.refreshDropzoneFiles(for: id)
            } catch {
                self.appendLog(to: id, level: .warn, message: "上传失败：\(error.localizedDescription)")
                self.showToast("上传失败：\(error.localizedDescription)")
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
                self.showToast("已保存至「下载/\(name)」")
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                self.showToast("下载失败：\(error.localizedDescription)")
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
                self.showToast("已删除 \(name)")
                self.refreshDropzoneFiles(for: id)
            } catch {
                self.showToast("删除失败：\(error.localizedDescription)")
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
                self.appendLog(to: id, level: .ok, message: "基站探测完成：\(report.band) PCI \(report.servingPCI)，共 \(report.neighbors.count) 个小区")
            } catch {
                self.appendLog(to: id, level: .warn, message: "基站探测失败：\(error.localizedDescription)")
                self.showToast("基站探测失败：\(error.localizedDescription)")
            }
        }
    }
}
