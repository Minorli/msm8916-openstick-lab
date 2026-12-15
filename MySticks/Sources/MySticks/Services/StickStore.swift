import AppKit
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class StickStore {
    var sticks: [StickDevice]
    var selectedStickID: String
    var selectedSection: SidebarSection = .overview
    var showSpeedInMenuBar: Bool = true
    var demoModeEnabled: Bool = false
    var isRefreshingLive: Bool = false
    var isBusyAction: Bool = false
    var adbAvailable: Bool = true
    var bannerMessage: String?
    var activeCallNumber: String?
    var activeCallDuration: Int = 0
    var selectedDiagnosticPreset: DiagnosticPreset = .modemSummary
    var diagnosticOutput: String = "选择诊断项后点击「运行」以获取设备信息。"
    var isRunningDiagnostic: Bool = false
    var scannedWiFiNetworks: [ScannedWiFiNetwork] = []
    var isScanningWiFi: Bool = false
    var macServiceOrder: [MacServiceOrderItem] = []
    var autoSyncAgentOnPlug: Bool = true
    var autoSwitch4GOnWiFiLoss: Bool = false
    var macWiFiOnline: Bool = true
    var bundledAgentManifest: AgentManifest?
    var speedTestCN: HTTPSpeedTestResult?
    var speedTestGlobal: HTTPSpeedTestResult?
    var runningSpeedTestRegion: String?
    var stickSystemLogsOutput: String = ""
    var isLoadingStickLogs: Bool = false

    private let bridge = ADBStickBridge()
    private let httpClient = StickHTTPClient()
    private let wifiWatcher = MacWiFiPathWatcher()
    private var bundledPayload: BundledAgentPayload?
    private var autoSyncedBoardKeys: Set<String> = []
    private var seenIncomingSMSKeys: Set<String> = []
    private var readSMSKeys: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "mysticks.readSMSKeys") ?? [])
    private var seenIncomingCallKeys: Set<String> = []
    private var simulatedSMSAdded: Set<String> = []
    private var wakeObserver: NSObjectProtocol?
    private var pollTask: Task<Void, Never>?
    private var callTimerTask: Task<Void, Never>?
    private var lastByteSample: [String: (rx: UInt64, tx: UInt64, date: Date)] = [:]
    private var lastHTTPByteSample: [String: (rx: UInt64, tx: UInt64, date: Date)] = [:]

    init() {
        let initial = StickStore.makeInitialSticks()
        self.sticks = initial
        self.selectedStickID = initial[0].id
        self.adbAvailable = bridge.findADBPath() != nil
        self.bundledPayload = AgentPayloadLocator.locate()
        self.bundledAgentManifest = bundledPayload?.manifest
        SMSNotifier.shared.setupIfPossible()
        setupSleepWakeObserver()
        setupMacWiFiWatcher()
        startPollingLoop()
    }

    private func setupSleepWakeObserver() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.appendLog(to: self.selectedStickID, level: .info, message: "Mac 已唤醒，正在重连设备…")
                try? await Task.sleep(for: .milliseconds(1500))
                for stick in self.sticks where stick.isConnected {
                    if let serial = stick.adbSerial {
                        let port = self.bridge.localAgentPort(for: stick.id, serial: serial)
                        await self.bridge.ensureAgentForward(serial: serial, localPort: port)
                    }
                }
                await self.pollOnce(showSuccessToast: false)
            }
        }
    }

    private func setupMacWiFiWatcher() {
        wifiWatcher.start { [weak self] wifiOnline in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.macWiFiOnline = wifiOnline
                guard self.autoSwitch4GOnWiFiLoss, !self.demoModeEnabled else { return }
                guard let stick = self.activeConnectedStick, stick.isLiveHardware else { return }
                let targetMode: HomeRoutingMode = wifiOnline ? .splitHomeOnly : .full4GAndHome
                if stick.homeRoutingMode != targetMode {
                    self.appendLog(
                        to: stick.id,
                        level: .info,
                        message: wifiOnline
                            ? "Wi-Fi 已恢复，切换为仅内网分流"
                            : "Wi-Fi 已断开，切换为全部流量"
                    )
                    self.applyHomeSubnets(
                        stick.homeSubnets,
                        mode: targetMode,
                        dnsServer: stick.homeDNSServer,
                        suffixes: stick.homeDNSSuffixes,
                        for: stick.id
                    )
                }
            }
        }
    }

    var selectedStick: StickDevice {
        get {
            sticks.first(where: { $0.id == selectedStickID }) ?? sticks[0]
        }
        set {
            if let idx = sticks.firstIndex(where: { $0.id == newValue.id }) {
                sticks[idx] = newValue
            }
        }
    }

    var activeConnectedStick: StickDevice? {
        if selectedStick.isConnected { return selectedStick }
        return sticks.first(where: \.isConnected)
    }

    var totalUnreadCount: Int {
        sticks.reduce(0) { $0 + $1.totalUnreadSMS }
    }

    // MARK: - Live Polling

    func refreshNow() {
        Task { [weak self] in
            await self?.pollOnce(showSuccessToast: true)
        }
    }

    func toggleDemoMode() {
        demoModeEnabled.toggle()
        if demoModeEnabled {
            applyDemoData()
            showToast("已开启演示模式")
        } else {
            showToast("已退出演示模式")
            Task { [weak self] in
                await self?.pollOnce(showSuccessToast: false)
            }
        }
    }

    private func startPollingLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.demoModeEnabled {
                    self.tickDemoTelemetry()
                } else {
                    await self.pollOnce(showSuccessToast: false)
                }
                try? await Task.sleep(for: .seconds(2.5))
            }
        }
    }

    private func pollOnce(showSuccessToast: Bool) async {
        guard !demoModeEnabled else { return }
        isRefreshingLive = true
        defer { isRefreshingLive = false }

        macServiceOrder = await bridge.fetchMacServiceOrder()

        do {
            let devices = try await bridge.listDevices()
            adbAvailable = true

            var seenIDs = Set<String>()
            for dev in devices {
                do {
                    let snap = try await bridge.probeStick(serial: dev.serial)
                    seenIDs.insert(snap.label)
                    applyLiveSnapshot(snap)
                } catch {
                    appendLog(to: selectedStickID, level: .warn, message: "探测设备 \(dev.serial) 失败：\(error.localizedDescription)")
                }
            }

            // Mark sticks not present in current ADB scan as disconnected
            for idx in sticks.indices {
                let id = sticks[idx].id
                if !seenIDs.contains(id) && sticks[idx].isLiveHardware {
                    sticks[idx].isConnected = false
                    sticks[idx].transport = .disconnected
                    sticks[idx].adbSerial = nil
                    sticks[idx].currentDownloadMbps = 0
                    sticks[idx].currentUploadMbps = 0
                }
            }

            if seenIDs.count == 1, let only = seenIDs.first, !selectedStick.isConnected {
                selectedStickID = only
            }
            if showSuccessToast {
                showToast(seenIDs.isEmpty ? "未检测到设备" : "已刷新（\(seenIDs.sorted().joined(separator: ", "))）")
            }
        } catch {
            adbAvailable = bridge.findADBPath() != nil
            if showSuccessToast {
                showToast("ADB 探测失败：\(error.localizedDescription)")
            }
        }
    }

    private func applyLiveSnapshot(_ snap: LiveStickSnapshot) {
        let now = Date()
        var dlMbps = 0.0
        var ulMbps = 0.0
        if let prev = lastByteSample[snap.label] {
            let dt = max(0.5, now.timeIntervalSince(prev.date))
            if snap.rxBytesTotal >= prev.rx && snap.txBytesTotal >= prev.tx {
                dlMbps = Double(snap.rxBytesTotal - prev.rx) * 8.0 / dt / 1_000_000.0
                ulMbps = Double(snap.txBytesTotal - prev.tx) * 8.0 / dt / 1_000_000.0
            }
        }
        lastByteSample[snap.label] = (snap.rxBytesTotal, snap.txBytesTotal, now)

        let idx: Int
        if let existing = sticks.firstIndex(where: { $0.id == snap.label }) {
            idx = existing
        } else {
            let created = StickStore.makePlaceholderStick(id: snap.label, nickname: snap.hostname)
            sticks.append(created)
            idx = sticks.count - 1
        }

        let wasDisconnected = !sticks[idx].isConnected || !sticks[idx].isLiveHardware

        sticks[idx].adbSerial = snap.serial
        sticks[idx].boardID = snap.boardID
        sticks[idx].backupStatus = ModemBackupVault.inspectStatus(boardID: snap.boardID)
        sticks[idx].isLiveHardware = true
        sticks[idx].isConnected = true
        sticks[idx].transport = .adbLive
        sticks[idx].firmwareVersion = snap.osName
        sticks[idx].modemRevision = snap.modemRevision
        sticks[idx].kernelVersion = snap.kernel
        sticks[idx].uptimeSeconds = snap.uptimeSeconds
        sticks[idx].cpuMHz = snap.cpuMHz
        sticks[idx].memoryTotalMB = snap.memTotalMB
        sticks[idx].memoryUsedMB = snap.memUsedMB
        sticks[idx].diskSummary = snap.diskSummary
        sticks[idx].activeUSBFunctions = snap.activeUSBFunctions
        sticks[idx].usbProtocol = snap.detectedUSBProtocol
        sticks[idx].managementIP = snap.usbIP
        sticks[idx].wifiIP = snap.wifiIP
        sticks[idx].ipAddress = snap.wwanIP
        sticks[idx].apn = snap.apn
        sticks[idx].activeSIMSlot = snap.activeSIMSlot
        sticks[idx].supportsDualSIMSwitch = snap.supportsSIMSwitch
        sticks[idx].modemState = snap.modemState
        sticks[idx].modemFailedReason = snap.modemFailedReason
        sticks[idx].supportedBands = snap.supportedBands
        sticks[idx].socks5Running = snap.socks5Running
        sticks[idx].homeSubnets = snap.homeSubnets
        sticks[idx].homeRoutingMode = snap.homeRoutingMode
        sticks[idx].vpnStatusSummary = snap.vpnStatusSummary
        sticks[idx].wifiRole = snap.wifiRole
        sticks[idx].connectedSTASSID = snap.connectedSTASSID
        sticks[idx].hasSoundCard = snap.hasSoundCard
        sticks[idx].voiceEmergencyOnly = snap.voiceEmergencyOnly

        // Evaluate embedded stickd Agent sync status (Triple-Verify: bundle_sha256 + on-disk binary + live running /healthz)
        if let bundled = bundledPayload?.manifest {
            let syncKey = "\(snap.boardID)-\(bundled.effectiveBundleSHA)"
            let bundleMatches = (snap.installedAgentManifest?.effectiveBundleSHA == bundled.effectiveBundleSHA)
            let diskMatches = (snap.agentDiskBinarySHA == bundled.sha256)
            let runningMatches = (snap.agentRunningHealthSHA == bundled.sha256)

            if let installed = snap.installedAgentManifest, snap.agentServiceActive {
                sticks[idx].installedAgentSHA = snap.agentRunningHealthSHA.isEmpty ? installed.sha256 : snap.agentRunningHealthSHA
                sticks[idx].agentCapabilities = installed.capabilities
                let localPort = bridge.localAgentPort(for: snap.label, serial: snap.serial)
                Task { [weak self] in
                    guard let self else { return }
                    await self.bridge.ensureAgentForward(serial: snap.serial, localPort: localPort)
                    await self.enrichFromStickdHTTP(stickID: snap.label, localPort: localPort, usbIP: snap.usbIP)
                }
                if bundleMatches && diskMatches && runningMatches {
                    sticks[idx].agentSyncState = .upToDate(version: installed.agentVersion, shaPrefix: String(bundled.effectiveBundleSHA.prefix(8)))
                } else {
                    sticks[idx].agentSyncState = .updateAvailable(installedVersion: installed.agentVersion, bundledVersion: bundled.agentVersion)
                    if autoSyncAgentOnPlug && !autoSyncedBoardKeys.contains(syncKey) {
                        autoSyncedBoardKeys.insert(syncKey)
                        deployOrUpgradeAgent(for: snap.label)
                    }
                }
            } else {
                sticks[idx].installedAgentSHA = ""
                sticks[idx].agentCapabilities = []
                if case .deploying = sticks[idx].agentSyncState {
                    // keep deploying label
                } else {
                    sticks[idx].agentSyncState = .notInstalled(bundledVersion: bundled.agentVersion)
                }
                if autoSyncAgentOnPlug && !autoSyncedBoardKeys.contains(syncKey) {
                    autoSyncedBoardKeys.insert(syncKey)
                    deployOrUpgradeAgent(for: snap.label)
                }
            }
        }

        sticks[idx].hotspot.enabled = snap.wifiEnabled
        sticks[idx].hotspot.ssid = snap.wifiSSID
        sticks[idx].hotspot.channel = snap.wifiChannel
        sticks[idx].hotspot.connectedClients = snap.wifiClients

        let usbActive = (snap.usbIP != "—" && !snap.usbIP.isEmpty && snap.detectedUSBProtocol != .adbOnly)
        if snap.wifiEnabled && usbActive {
            sticks[idx].workMode = .hybrid
        } else if snap.wifiEnabled {
            sticks[idx].workMode = .wifiHotspot
        } else {
            sticks[idx].workMode = .usbDirect
        }

        if snap.modemFailedReason == "sim-missing" {
            sticks[idx].carrier = "未插 SIM 卡"
            sticks[idx].dataEnabled = false
            sticks[idx].rf.band = snap.supportedBands.isEmpty ? "LTE" : snap.supportedBands.joined(separator: "/")
            sticks[idx].rf.networkType = "无卡"
            sticks[idx].rf.rsrp = -140
            sticks[idx].rf.sinr = 0
        } else {
            sticks[idx].carrier = snap.operatorName.isEmpty ? snap.modemState : snap.operatorName
            sticks[idx].dataEnabled = (snap.modemState == "connected" && snap.wwanIP != "—" && !snap.wwanIP.isEmpty)
            sticks[idx].rf.networkType = snap.accessTech.isEmpty ? snap.modemState.uppercased() : snap.accessTech
            if sticks[idx].rf.band.isEmpty || sticks[idx].rf.band.hasPrefix("LTE") || sticks[idx].rf.band.hasPrefix("支持 ") {
                sticks[idx].rf.band = snap.supportedBands.isEmpty ? "LTE" : snap.supportedBands.joined(separator: " / ")
            }
            if snap.signalPercent > 0 && sticks[idx].rf.rsrp <= -135 {
                sticks[idx].rf.rsrp = -120 + Int(Double(snap.signalPercent) * 0.5)
            }
        }

        if snap.modemFailedReason == "sim-missing" {
            sticks[idx].voiceCapability = .unavailable
        } else if snap.hasSoundCard {
            sticks[idx].voiceCapability = .csFallbackOnly
        } else if !snap.voiceEmergencyOnly {
            sticks[idx].voiceCapability = .signalingReadyNoAudio
        } else {
            sticks[idx].voiceCapability = .untested
        }

        sticks[idx].currentDownloadMbps = (dlMbps * 100).rounded() / 100
        sticks[idx].currentUploadMbps = (ulMbps * 100).rounded() / 100
        if !snap.agentServiceActive {
            sticks[idx].trafficHistory.append(
                TrafficSample(timestamp: now, downloadMbps: dlMbps, uploadMbps: ulMbps)
            )
            if sticks[idx].trafficHistory.count > 36 {
                sticks[idx].trafficHistory.removeFirst(sticks[idx].trafficHistory.count - 36)
            }
        }

        if !snap.smsItems.isEmpty && !snap.agentServiceActive {
            sticks[idx].smsThreads = mergeSMSThreads(stickID: snap.label, live: snap.smsItems, archived: [])
        }

        if wasDisconnected {
            sticks[idx].logs.insert(
                DiagnosticLogEntry(
                    date: now,
                    level: .ok,
                    message: "已连接实机 \(snap.hostname)（USB: \(snap.activeUSBFunctions.joined(separator: " + "))，Modem: \(snap.modemState)\(snap.modemFailedReason.isEmpty ? "" : " / \(snap.modemFailedReason)")）"
                ),
                at: 0
            )
        }
    }

    // MARK: - Live + Mock Controls

    func selectStick(_ id: String) {
        selectedStickID = id
    }

    func setWorkMode(_ mode: StickWorkMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            let needHotspot = (mode == .wifiHotspot || mode == .hybrid)
            runHardwareAction(stickID: id, label: "切换为\(mode.rawValue)") {
                await self.ensureHTTPChannel(for: id)
                do {
                    try await self.httpClient.setWorkMode(mode.apiValue, for: id)
                } catch {
                    AppLogger.shared.log(stickID: id, level: "WARN", message: "HTTP setWorkMode(\(mode.apiValue)) 失败: \(error.localizedDescription)，回退 ADB")
                    try await self.bridge.setHotspotEnabled(serial: serial, enabled: needHotspot)
                }
            }
        } else {
            updateStick(id) { s in
                s.workMode = mode
                s.hotspot.enabled = (mode == .wifiHotspot || mode == .hybrid)
                if mode == .wifiHotspot { s.usbProtocol = .adbOnly } else if s.usbProtocol == .adbOnly { s.usbProtocol = .cdcNCM }
            }
            showToast("已切换为\(mode.rawValue)")
        }
    }

    func toggleCellularData(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.dataEnabled
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启蜂窝数据" : "关闭蜂窝数据") {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setCellularData(target, for: id)
            }
            updateStick(id) { s in s.dataEnabled = target }
        } else {
            updateStick(id) { s in s.dataEnabled = target }
            showToast(target ? "蜂窝数据已开启" : "蜂窝数据已关闭")
        }
    }

    func toggleDataRoaming(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.dataRoaming
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "允许数据漫游" : "关闭数据漫游") {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setDataRoaming(target, for: id)
            }
            updateStick(id) { s in s.dataRoaming = target }
        } else {
            updateStick(id) { s in s.dataRoaming = target }
            showToast(target ? "已允许数据漫游" : "已关闭数据漫游")
        }
    }

    func runSpeedTest(region: String, for id: String) {
        guard runningSpeedTestRegion == nil else { return }
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let isGlobal = (region == "global")
        runningSpeedTestRegion = region

        if !stick.isLiveHardware || demoModeEnabled {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                await MainActor.run {
                    guard let self else { return }
                    let mock = HTTPSpeedTestResult(
                        region: region,
                        target: isGlobal ? "Cloudflare Global" : "阿里云镜像",
                        latencyMs: isGlobal ? 168 : 42,
                        downloadMbps: isGlobal ? 18.4 : 29.6,
                        bytes: 2_097_152,
                        durationMs: 700,
                        egressMode: stick.wgEgressMode.apiValue,
                        testedAt: ""
                    )
                    if isGlobal { self.speedTestGlobal = mock } else { self.speedTestCN = mock }
                    self.runningSpeedTestRegion = nil
                }
            }
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                let res = try await self.httpClient.runSpeedTest(region: region, for: id)
                if isGlobal { self.speedTestGlobal = res } else { self.speedTestCN = res }
                self.appendLog(to: id, level: .ok, message: "\(isGlobal ? "国际" : "国内")测速：\(res.target) · \(res.latencyMs) ms · \(res.downloadMbps) Mbps")
            } catch {
                self.appendLog(to: id, level: .warn, message: "测速失败：\(error.localizedDescription)")
                self.showToast("测速失败：\(error.localizedDescription)")
            }
            self.runningSpeedTestRegion = nil
        }
    }

    func setUSBProtocol(_ proto: USBProtocolMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "切换 USB 为 \(proto.displayName)") {
                try await self.bridge.switchUSBProtocol(serial: serial, mode: proto)
            }
        } else {
            updateStick(id) { s in s.usbProtocol = proto }
            showToast("USB 协议已设为 \(proto.displayName)")
        }
    }

    func toggleHotspot(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.hotspot.enabled
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启 Wi-Fi 热点" : "关闭 Wi-Fi 热点") {
                try await self.bridge.setHotspotEnabled(serial: serial, enabled: target)
            }
        } else {
            updateStick(id) { s in
                s.hotspot.enabled = target
                s.workMode = target ? .hybrid : .usbDirect
            }
            showToast(target ? "热点已开启（演示）" : "热点已关闭（演示）")
        }
    }

    func applyHotspotConfig(for id: String, ssid: String, password: String, channel: Int) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSSID.isEmpty else {
            showToast("SSID 不能为空")
            return
        }
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "更新热点配置（\(trimmedSSID) / 信道 \(channel)）") {
                try await self.bridge.updateHotspotConfig(
                    serial: serial,
                    ssid: trimmedSSID,
                    password: password.isEmpty ? nil : password,
                    channel: channel
                )
            }
        } else {
            updateStick(id) { s in
                s.hotspot.ssid = trimmedSSID
                s.hotspot.channel = channel
                if !password.isEmpty { s.hotspot.password = password }
            }
            showToast("热点配置已保存（演示）")
        }
    }

    func applyAPN(for id: String, apn: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let trimmed = apn.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? "自动 APN" : "APN：\(trimmed)"
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "设置 \(label)") {
                await self.ensureHTTPChannel(for: id)
                if (try? await self.httpClient.setAPN(trimmed, for: id)) == nil, !trimmed.isEmpty {
                    try await self.bridge.setAPN(serial: serial, apn: trimmed)
                }
            }
        } else {
            updateStick(id) { s in s.apn = trimmed.isEmpty ? "自动" : trimmed }
            showToast("已设置 \(label)")
        }
    }

    func toggleAirplaneMode(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.airplaneMode
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启飞行模式" : "关闭飞行模式") {
                try await self.bridge.setAirplaneMode(serial: serial, enabled: target)
            }
            updateStick(id) { s in s.airplaneMode = target }
        } else {
            updateStick(id) { s in s.airplaneMode = target }
            showToast(target ? "飞行模式已开启（演示）" : "飞行模式已关闭（演示）")
        }
    }

    func toggleSOCKS5Proxy(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.socks5Running
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "启动本地 4G SOCKS5 代理 (127.0.0.1:10808)" : "停止本地 SOCKS5 代理") {
                if target {
                    _ = try await self.bridge.startSOCKS5Proxy(serial: serial)
                } else {
                    try await self.bridge.stopSOCKS5Proxy(serial: serial)
                }
            }
        } else {
            updateStick(id) { s in s.socks5Running = target }
            showToast(target ? "本地 SOCKS5 代理已启动（演示）" : "SOCKS5 代理已停止（演示）")
        }
    }

    func togglePrimaryMacRoute(for id: String) {
        updateStick(id) { stick in
            stick.preferAsMacPrimaryRoute.toggle()
        }
        showToast("已更新路由偏好（需 USB NCM 网卡就绪后生效）")
    }

    func switchSIMSlot(_ slot: Int, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let slotName = (slot == 1) ? "外置实体卡槽" : "板载贴片卡（中国电信 MFF2）"
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "切换 SIM 通路至「\(slotName)」并重载 ModemManager") {
                try await self.bridge.switchSIMSlot(serial: serial, slot: slot)
            }
        } else {
            updateStick(id) { s in s.activeSIMSlot = slot }
            showToast("已切换至 \(slotName)（演示）")
        }
    }

    func triggerADBRecovery(for id: String) {
        setUSBProtocol(.cdcNCM, for: id)
    }

    // MARK: - Embedded Agent Deploy / Upgrade / Uninstall

    func deployOrUpgradeAgent(for id: String) {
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
        updateStick(id) { s in
            s.agentSyncState = .deploying(stage: "正在安装 v\(payload.manifest.agentVersion)…")
        }
        isBusyAction = true
        appendLog(to: id, level: .info, message: "安装 stickd v\(payload.manifest.agentVersion)…")

        Task { [weak self] in
            guard let self else { return }
            do {
                let localPort = self.bridge.localAgentPort(for: id, serial: serial)
                let output = try await self.bridge.deployOrUpgradeAgent(serial: serial, payload: payload, localPort: localPort)
                self.appendLog(to: id, level: .ok, message: "stickd 已更新至 v\(payload.manifest.agentVersion)")
                self.diagnosticOutput = output
                self.showToast("服务已更新至 v\(payload.manifest.agentVersion)")
                await self.pollOnce(showSuccessToast: false)
            } catch {
                self.updateStick(id) { s in s.agentSyncState = .failed(error.localizedDescription) }
                self.appendLog(to: id, level: .warn, message: "stickd 更新失败：\(error.localizedDescription)")
                self.showToast("服务更新失败：\(error.localizedDescription)")
            }
            self.isBusyAction = false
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
        runHardwareAction(stickID: id, label: "干净卸载棒内 stickd Agent") {
            let localPort = self.bridge.localAgentPort(for: id, serial: serial)
            _ = try await self.bridge.uninstallAgent(serial: serial, installerURL: payload.installerURL, localPort: localPort)
        }
    }

    // MARK: - Wi-Fi STA Scanner & Client Connect

    func scanWiFiNetworks(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        isScanningWiFi = true
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            appendLog(to: id, level: .info, message: "正在扫描周围 2.4 GHz Wi-Fi 信号…")
            Task { [weak self] in
                guard let self else { return }
                do {
                    let list = try await self.bridge.scanWiFiNetworks(serial: serial)
                    self.scannedWiFiNetworks = list
                    self.appendLog(to: id, level: .ok, message: "扫描完成，发现 \(list.count) 个 Wi-Fi 网络")
                    self.showToast("发现 \(list.count) 个周边 Wi-Fi")
                } catch {
                    self.appendLog(to: id, level: .warn, message: "Wi-Fi 扫描失败：\(error.localizedDescription)")
                    self.showToast("扫描失败：\(error.localizedDescription)")
                }
                self.isScanningWiFi = false
            }
        } else {
            scannedWiFiNetworks = [
                ScannedWiFiNetwork(ssid: "Home-2.4G", signal: 88, security: "WPA2", channel: 6, inUse: false),
                ScannedWiFiNetwork(ssid: "Office-Guest", signal: 64, security: "WPA2", channel: 11, inUse: false),
                ScannedWiFiNetwork(ssid: "Hotel-FreeWiFi", signal: 42, security: "开放", channel: 1, inUse: false)
            ]
            isScanningWiFi = false
            showToast("已载入模拟 Wi-Fi 列表（演示）")
        }
    }

    func connectWiFiSTA(for id: String, ssid: String, password: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "连接 Wi-Fi「\(ssid)」(STA 模式)") {
                try await self.bridge.connectWiFiSTA(serial: serial, ssid: ssid, password: password)
            }
        } else {
            updateStick(id) { s in
                s.wifiRole = .clientSTA
                s.connectedSTASSID = ssid
                s.hotspot.enabled = false
            }
            showToast("已连接 Wi-Fi「\(ssid)」（演示）")
        }
    }

    // MARK: - Home Split-Routing (RFC 3442 Option 121)

    func applyHomeSubnets(
        _ subnets: [String],
        mode: HomeRoutingMode,
        dnsServer: String = "",
        suffixes: [String] = [],
        for id: String
    ) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if !demoModeEnabled && !macWiFiOnline && mode == .splitHomeOnly {
            showToast("Mac 未连接 Wi-Fi，当前仅可使用全部流量模式")
            return
        }
        let cleaned = subnets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains("/") && $0 != "0.0.0.0/0" }
        let cleanedSuffixes = suffixes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let modeKey = (mode == .splitHomeOnly) ? "split" : "full"

        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            runHardwareAction(
                stickID: id,
                label: "应用棒内分流模式（\(mode.rawValue)，\(cleaned.count) 条回家网段）"
            ) {
                let localPort = self.bridge.localAgentPort(for: id, serial: serial)
                await self.bridge.ensureAgentForward(serial: serial, localPort: localPort)
                await self.httpClient.setBaseURL("http://127.0.0.1:\(localPort)", for: id)
                if (try? await self.httpClient.applyHomeRoutes(
                    subnets: cleaned,
                    mode: modeKey,
                    dnsServer: dnsServer,
                    suffixes: cleanedSuffixes,
                    for: id
                )) == nil {
                    try await self.bridge.applyHomeRoutesOption121(serial: serial, subnets: cleaned, mode: mode, gatewayIP: stick.managementIP)
                }
            }
        } else {
            updateStick(id) { s in
                s.homeSubnets = cleaned
                s.homeRoutingMode = mode
                s.homeDNSServer = dnsServer
                s.homeDNSSuffixes = cleanedSuffixes
            }
            showToast("已更新棒内分流模式（演示）")
        }
    }

    // MARK: - P0/P1/P2 Hardening, Backup Vault, WireGuard, Webhook & eUICC

    private func ensureHTTPChannel(for id: String) async {
        guard let stick = sticks.first(where: { $0.id == id }),
              let serial = stick.adbSerial else { return }
        let port = bridge.localAgentPort(for: id, serial: serial)
        await bridge.ensureAgentForward(serial: serial, localPort: port)
        await httpClient.setBaseURL("http://127.0.0.1:\(port)", for: id)
    }

    private func enrichFromStickdHTTP(stickID: String, localPort: Int, usbIP: String? = nil) async {
        do {
            let (st, baseURL) = try await httpClient.fetchStatus(for: stickID, localPort: localPort, usbIP: usbIP)
            let nowUnix = Int64(Date().timeIntervalSince1970)
            let drift = Int(nowUnix - st.systemTimeUnix)

            // P0.1: Auto-sync stick RTC clock whenever drift > 5 seconds (prevents WireGuard/TLS failures!)
            if abs(drift) > 5 {
                try? await httpClient.syncSystemTime(unix: nowUnix, for: stickID)
                appendLog(to: stickID, level: .ok, message: "检测到棒内无电池时钟偏差 \(drift)s，已自动对齐至 Mac 标准时间")
            }

            let fetchedPIN = (try? await httpClient.fetchWebPIN(for: stickID)) ?? ""
            let fetchedHook = try? await httpClient.fetchWebhookConfig(for: stickID)
            let fetchedWG = try? await httpClient.fetchWireGuard(for: stickID)
            let fetchedArchive = (try? await httpClient.fetchSMSArchive(for: stickID)) ?? []

            let resolvedLiveCalls: [LiveCallRecord] = (st.activeCalls ?? []).map { c in
                LiveCallRecord(
                    id: c.id,
                    number: c.number,
                    direction: c.direction,
                    state: c.state,
                    stateReason: c.stateReason,
                    audioPort: c.audioPort
                )
            }
            let liveSMSConverted: [LiveSMSItem] = st.smsItems.map {
                LiveSMSItem(id: $0.id, number: $0.number, text: $0.text, timestamp: $0.timestamp, state: $0.state)
            }
            let mergedThreads = mergeSMSThreads(stickID: stickID, live: liveSMSConverted, archived: fetchedArchive)

            let dailyPoints: [DailyTrafficPoint] = (st.dailyTraffic ?? []).map {
                DailyTrafficPoint(date: $0.date, rxBytes: $0.rxBytes, txBytes: $0.txBytes)
            }
            let nowDate = Date()
            var httpDlMbps: Double?
            var httpUlMbps: Double?
            if let prev = lastHTTPByteSample[stickID] {
                let dt = max(0.5, nowDate.timeIntervalSince(prev.date))
                if st.rxBytesTotal >= prev.rx && st.txBytesTotal >= prev.tx {
                    httpDlMbps = Double(st.rxBytesTotal - prev.rx) * 8.0 / dt / 1_000_000.0
                    httpUlMbps = Double(st.txBytesTotal - prev.tx) * 8.0 / dt / 1_000_000.0
                }
            }
            lastHTTPByteSample[stickID] = (st.rxBytesTotal, st.txBytesTotal, nowDate)

            updateStick(stickID) { s in
                s.transport = baseURL.contains("127.0.0.1") ? .stickdHTTP : .usbEthernet
                s.systemTimeDriftSec = abs(drift) > 5 ? 0 : drift
                s.registrationState = st.registrationState
                if let opCode = st.operatorCode, !opCode.isEmpty { s.operatorCode = opCode }
                if let de = st.dataEnabled { s.dataEnabled = de }
                if let dr = st.dataRoaming { s.dataRoaming = dr }
                let httpUSBActive = (st.usbIP != "—" && !st.usbIP.isEmpty && st.detectedUSBProtocol != "仅 ADB 调试")
                if st.wifiEnabled && httpUSBActive {
                    s.workMode = .hybrid
                } else if st.wifiEnabled {
                    s.workMode = .wifiHotspot
                } else {
                    s.workMode = .usbDirect
                }
                s.flashGuardEnabled = st.flashGuardEnabled
                s.mssClampingActive = st.mssClampingActive
                s.sshWeakPasswordWarn = st.sshWeakPasswordWarn
                s.wgInstalled = fetchedWG?.installed ?? st.wgInstalled
                s.wgConfigured = fetchedWG?.configured ?? st.wgConfigured
                s.wgActive = fetchedWG?.active ?? st.wgActive
                let egressRaw = fetchedWG?.egressMode ?? st.wgEgressMode ?? (s.wgActive ? "home" : "off")
                s.wgEgressMode = WireGuardEgressMode(apiValue: egressRaw)
                if let redacted = fetchedWG?.configRedacted {
                    s.wgConfigPreview = redacted
                }
                if !st.vpnStatusSummary.isEmpty {
                    s.vpnStatusSummary = st.vpnStatusSummary
                }
                s.homeDNSServer = st.homeDNSServer
                s.homeDNSSuffixes = st.homeDNSSuffixes
                s.powerSource = st.powerSource
                s.smsArchiveCount = max(st.smsArchiveCount, fetchedArchive.count)
                s.lpacInstalled = st.lpacInstalled
                s.monthlyUsedGB = Double(st.monthlyRxBytes + st.monthlyTxBytes) / 1_073_741_824.0
                if let trx = st.todayRxBytes, let ttx = st.todayTxBytes {
                    s.todayUsedMB = Double(trx + ttx) / 1_048_576.0
                }
                if let srx = st.sessionRxBytes, let stx = st.sessionTxBytes {
                    s.sessionUsedMB = Double(srx + stx) / 1_048_576.0
                }
                s.dailyTraffic = dailyPoints
                if let dl = httpDlMbps, let ul = httpUlMbps {
                    s.currentDownloadMbps = (dl * 100).rounded() / 100
                    s.currentUploadMbps = (ul * 100).rounded() / 100
                    s.trafficHistory.append(TrafficSample(timestamp: nowDate, downloadMbps: dl, uploadMbps: ul))
                    if s.trafficHistory.count > 48 {
                        s.trafficHistory.removeFirst(s.trafficHistory.count - 48)
                    }
                }
                if let imei = st.imei, !imei.isEmpty { s.imei = imei }
                if let own = st.ownNumber, !own.isEmpty { s.ownNumber = own }
                if let iccid = st.iccid, !iccid.isEmpty { s.iccid = iccid }
                if let imsi = st.imsi, !imsi.isEmpty { s.imsi = imsi }
                if let simOp = st.simOperatorName, !simOp.isEmpty { s.simOperatorName = simOp }
                if let rsrp = st.rsrp, rsrp != 0 { s.rf.rsrp = Int(rsrp.rounded()) }
                if let rsrq = st.rsrq, rsrq != 0 { s.rf.rsrq = Int(rsrq.rounded()) }
                if let sinr = st.sinr, sinr != 0 { s.rf.sinr = (sinr * 10).rounded() / 10 }
                if let band = st.activeBand, !band.isEmpty { s.rf.band = band }
                if let earfcn = st.earfcn, earfcn > 0 { s.earfcn = earfcn }
                if let pciStr = st.pci, let pciInt = Int(pciStr) { s.rf.pci = pciInt }
                if let cid = st.cellID, !cid.isEmpty { s.rf.cellID = cid }
                if let tac = st.tac, !tac.isEmpty { s.tac = tac }
                if let cb = st.currentBands, !cb.isEmpty { s.currentBands = cb }
                if let am = st.allowedMode, !am.isEmpty { s.allowedMode = am }
                if let lm = st.ledsMuted { s.ledsMuted = lm }
                s.liveCalls = resolvedLiveCalls
                if s.isSIMMissing {
                    s.voiceCapability = .unavailable
                } else if s.hasSoundCard {
                    s.voiceCapability = .csFallbackOnly
                } else if !s.voiceEmergencyOnly {
                    s.voiceCapability = .signalingReadyNoAudio
                } else {
                    s.voiceCapability = .untested
                }
                if !mergedThreads.isEmpty {
                    s.smsThreads = mergedThreads
                } else if !s.isSIMMissing && !simulatedSMSAdded.contains(stickID) {
                    s.smsThreads = []
                }
                if !fetchedPIN.isEmpty { s.webPIN = fetchedPIN }
                if let h = fetchedHook {
                    s.webhookURL = h.webhookURL
                    s.webhookKind = h.webhookKind
                    s.autoCleanSIMSlots = h.autoCleanSIMSlots
                }
            }

            // Sync active call timer with real modem call state for selected stick
            if stickID == selectedStickID {
                if let active = resolvedLiveCalls.first(where: { $0.isActiveOrConnecting }) {
                    if activeCallNumber != active.number {
                        activeCallNumber = active.number
                        activeCallDuration = 0
                        startCallDurationTimer()
                    }
                } else if !demoModeEnabled, activeCallNumber != nil {
                    stopCallDurationTimer()
                }
            }

            // Notify on newly ringing incoming calls
            for call in resolvedLiveCalls where call.isRingingIn {
                let key = "\(stickID)|call|\(call.id)|\(call.number)"
                if seenIncomingCallKeys.insert(key).inserted {
                    SMSNotifier.shared.postIncomingCall(number: call.number, stickLabel: stickID)
                    appendLog(to: stickID, level: .info, message: "收到来电：\(call.number)（Call #\(call.id)）")
                }
            }

            // Post native macOS notification for newly arrived real incoming SMS
            for item in st.smsItems where item.state.lowercased() != "sent" {
                let key = "\(stickID)|\(item.id)|\(item.number)|\(item.text)"
                if seenIncomingSMSKeys.insert(key).inserted {
                    let msg = SMSMessage(sender: item.number, body: item.text, date: Self.parseSMSTimestamp(item.timestamp), isIncoming: true, isRead: false)
                    SMSNotifier.shared.postIncomingSMS(sender: item.number, body: item.text, otp: msg.extractedOTP)
                }
            }
        } catch {
            // Silently keep ADB fallback if stickd HTTP isn't reachable yet
        }
    }

    func backupModemPartitions(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }),
              let serial = stick.adbSerial,
              stick.isLiveHardware,
              let adbPath = bridge.findADBPath() else {
            showToast("请先连接真机棒子再执行基带冷备份")
            return
        }
        let boardID = stick.boardID.isEmpty ? stick.label : stick.boardID
        isBusyAction = true
        appendLog(to: id, level: .info, message: "正在冷备份基带校准分区 (fsg/fsc/modemst1/modemst2) 至本机安全保险箱…")
        Task.detached { [weak self] in
            do {
                let status = try ModemBackupVault.performColdBackup(adbPath: adbPath, serial: serial, boardID: boardID)
                await MainActor.run {
                    guard let self else { return }
                    self.updateStick(id) { s in s.backupStatus = status }
                    self.appendLog(to: id, level: .ok, message: "基带冷备份完成（\(status.partitionCount) 个关键分区 + SHA256SUMS.txt，保存在 Application Support）")
                    self.showToast("基带校准分区已冷备份至本机保险箱")
                    self.isBusyAction = false
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    self.appendLog(to: id, level: .warn, message: "基带冷备份失败：\(error.localizedDescription)")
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

    func saveWireGuard(config: String?, enabled: Bool?, for id: String) {
        runHardwareAction(stickID: id, label: enabled == true ? "启动 WireGuard 回家隧道" : (enabled == false ? "停止 WireGuard 隧道" : "保存 WireGuard 配置")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.saveWireGuard(config: config, enabled: enabled, for: id)
        }
    }

    func setWireGuardEgressMode(_ mode: WireGuardEgressMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if !stick.isLiveHardware || demoModeEnabled {
            updateStick(id) { s in
                s.wgEgressMode = mode
                s.wgActive = (mode != .off)
            }
            showToast("已切换棒子出口为「\(mode.rawValue)」（演示）")
            return
        }
        if mode != .off && !stick.wgConfigured {
            showToast("棒内尚未导入 WireGuard 配置，请先点击「编辑配置」保存 /opt/mysticks/wg/home.conf")
            return
        }
        let subnets = stick.homeSubnets
        let homeDNS = stick.homeDNSServer
        runHardwareAction(stickID: id, label: "切换出口为\(mode.rawValue)") {
            await self.ensureHTTPChannel(for: id)
            let info = try await self.httpClient.setWireGuardEgressMode(
                mode.apiValue,
                homeSubnets: subnets,
                homeDNS: homeDNS,
                for: id
            )
            await MainActor.run {
                self.updateStick(id) { s in
                    s.wgActive = info.active
                    s.wgConfigured = info.configured
                    s.wgInstalled = info.installed
                    s.wgEgressMode = WireGuardEgressMode(apiValue: info.egressMode ?? mode.apiValue)
                    if let redacted = info.configRedacted {
                        s.wgConfigPreview = redacted
                    }
                }
            }
        }
    }

    func saveWebhook(url: String, kind: String, autoClean: Bool, for id: String) {
        runHardwareAction(stickID: id, label: "保存短信远程转发与 SIM 自动清理设置") {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.saveWebhookConfig(url: url, kind: kind, autoClean: autoClean, for: id)
        }
    }

    func refreshEUICCInfo(for id: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                let info = try await self.httpClient.fetchEUICCInfo(for: id)
                self.updateStick(id) { s in
                    s.lpacInstalled = info.lpacInstalled
                    s.euiccMessage = info.message
                }
                self.showToast(info.lpacInstalled ? "已刷新 eUICC 状态" : "基带 QMI 就绪，待安装 lpac")
            } catch {
                self.showToast("eUICC 查询失败：\(error.localizedDescription)")
            }
        }
    }

    func downloadEUICCProfile(activationCode: String, for id: String) {
        runHardwareAction(stickID: id, label: "通过 QMI lpac 下载 eSIM Profile") {
            await self.ensureHTTPChannel(for: id)
            _ = try await self.httpClient.downloadEUICC(activationCode: activationCode, for: id)
        }
    }

    func setMonthlyQuota(_ gb: Double, for id: String) {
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

    func applyRadioPolicy(allowedMode: String, bands: [String], for id: String) {
        let desc = bands.isEmpty ? "切换网络制式 (\(allowedMode))" : "锁定制式与频段 (\(bands.joined(separator: "/")))"
        runHardwareAction(stickID: id, label: desc) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setRadioPolicy(allowedMode: allowedMode, bands: bands, for: id)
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

    // MARK: - SMS

    func markThreadRead(contact: String, stickID: String) {
        var added = false
        updateStick(stickID) { stick in
            guard let tIdx = stick.smsThreads.firstIndex(where: { $0.contact == contact }) else { return }
            for mIdx in stick.smsThreads[tIdx].messages.indices {
                stick.smsThreads[tIdx].messages[mIdx].isRead = true
                let k = stick.smsThreads[tIdx].messages[mIdx].storageKey
                if !k.isEmpty {
                    if readSMSKeys.insert("\(stickID)|\(k)").inserted {
                        added = true
                    }
                }
            }
        }
        if added {
            UserDefaults.standard.set(Array(readSMSKeys), forKey: "mysticks.readSMSKeys")
        }
    }

    func sendSMS(to contact: String, displayName: String? = nil, body: String, stickID: String) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let stick = sticks.first(where: { $0.id == stickID }) else { return }

        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            if stick.isSIMMissing {
                showToast("当前棒子未检测到 SIM 卡（sim-missing），无法发短信")
                return
            }
            runHardwareAction(stickID: stickID, label: "发送短信至 \(contact)") {
                await self.ensureHTTPChannel(for: stickID)
                if (try? await self.httpClient.sendSMS(number: contact, text: trimmed, for: stickID)) == nil {
                    try await self.bridge.sendSMS(serial: serial, number: contact, body: trimmed)
                }
            }
        }

        let msg = SMSMessage(sender: "我", body: trimmed, date: Date(), isIncoming: false, isRead: true)
        updateStick(stickID) { s in
            if let idx = s.smsThreads.firstIndex(where: { $0.contact == contact }) {
                s.smsThreads[idx].messages.append(msg)
            } else {
                s.smsThreads.insert(SMSThread(contact: contact, displayName: displayName ?? contact, messages: [msg]), at: 0)
            }
        }
    }

    func deleteSMS(_ message: SMSMessage, for stickID: String) {
        guard let stick = sticks.first(where: { $0.id == stickID }) else { return }
        if stick.isLiveHardware, !demoModeEnabled, (!message.modemSMSID.isEmpty || !message.storageKey.isEmpty) {
            runHardwareAction(stickID: stickID, label: "删除短信") {
                await self.ensureHTTPChannel(for: stickID)
                try await self.httpClient.deleteSMS(id: message.modemSMSID, key: message.storageKey, for: stickID)
            }
        }
        updateStick(stickID) { s in
            for idx in s.smsThreads.indices {
                s.smsThreads[idx].messages.removeAll { $0.id == message.id || (!message.storageKey.isEmpty && $0.storageKey == message.storageKey) }
            }
            s.smsThreads.removeAll { $0.messages.isEmpty }
        }
    }

    func simulateIncomingOTP(for id: String) {
        simulatedSMSAdded.insert(id)
        let code = String(Int.random(in: 100000...999999))
        let body = "【Homelab 验证】您的登录验证码是 \(code)，5 分钟内有效，请勿泄露给他人。"
        let msg = SMSMessage(sender: "10690999", body: body, date: Date(), isIncoming: true, isRead: false, storageKey: "sim-\(code)")
        updateStick(id) { stick in
            if let idx = stick.smsThreads.firstIndex(where: { $0.contact == "10690999" }) {
                stick.smsThreads[idx].messages.append(msg)
            } else {
                stick.smsThreads.insert(SMSThread(contact: "10690999", displayName: "Homelab 验证", messages: [msg]), at: 0)
            }
            stick.logs.insert(DiagnosticLogEntry(date: Date(), level: .info, message: "模拟短信到达（提取验证码 \(code)）"), at: 0)
        }
        SMSNotifier.shared.postIncomingSMS(sender: "10690999", body: body, otp: code)
        showToast("收到模拟验证码：\(code)")
    }

    func copyToClipboard(_ text: String, label: String = "已复制") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast("\(label)：\(text)")
    }

    // MARK: - Voice Call

    private func startCallDurationTimer() {
        callTimerTask?.cancel()
        callTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await MainActor.run { self?.activeCallDuration += 1 }
            }
        }
    }

    private func stopCallDurationTimer() {
        callTimerTask?.cancel()
        callTimerTask = nil
        activeCallNumber = nil
        activeCallDuration = 0
    }

    func startCall(number: String) {
        let clean = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let stick = selectedStick

        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled {
            if stick.isSIMMissing {
                showToast("未插 SIM 卡（仅紧急呼叫模式），请插卡后或切演示模式测试")
                return
            }
            runHardwareAction(stickID: stick.id, label: "发起呼叫 \(clean)") {
                await self.ensureHTTPChannel(for: stick.id)
                if (try? await self.httpClient.dialCall(number: clean, for: stick.id)) == nil {
                    _ = try await self.bridge.startCall(serial: serial, number: clean)
                }
            }
        }

        activeCallNumber = clean
        activeCallDuration = 0
        startCallDurationTimer()
    }

    func acceptCall(_ call: LiveCallRecord, for stickID: String) {
        runHardwareAction(stickID: stickID, label: "接听来电 \(call.number)") {
            await self.ensureHTTPChannel(for: stickID)
            try await self.httpClient.acceptCall(id: call.id, for: stickID)
        }
    }

    func hangupCall(_ call: LiveCallRecord? = nil, for stickID: String? = nil) {
        let targetID = stickID ?? selectedStickID
        guard let stick = sticks.first(where: { $0.id == targetID }) else { return }
        if stick.isLiveHardware, let serial = stick.adbSerial, !demoModeEnabled, !stick.isSIMMissing {
            let label = call.map { "挂断 \($0.number)" } ?? "挂断所有通话"
            runHardwareAction(stickID: targetID, label: label) {
                await self.ensureHTTPChannel(for: targetID)
                if (try? await self.httpClient.hangupCall(id: call?.id, for: targetID)) == nil {
                    try await self.bridge.hangupAllCalls(serial: serial)
                }
            }
        }
        stopCallDurationTimer()
    }

    func endCall() {
        hangupCall(nil, for: selectedStickID)
    }

    func sendDTMF(_ digit: String, for stickID: String) {
        guard let stick = sticks.first(where: { $0.id == stickID }),
              let active = stick.liveCalls.first(where: { $0.state.lowercased() == "active" }) else {
            return
        }
        Task { [weak self] in
            guard let self else { return }
            await self.ensureHTTPChannel(for: stickID)
            do {
                try await self.httpClient.sendDTMF(id: active.id, dtmf: digit, for: stickID)
                self.showToast("已发送 DTMF 按键：\(digit)")
            } catch {
                self.showToast("发送按键失败：\(error.localizedDescription)")
            }
        }
    }

    func clearTerminatedCalls(for stickID: String) {
        runHardwareAction(stickID: stickID, label: "清理已结束通话记录") {
            await self.ensureHTTPChannel(for: stickID)
            try await self.httpClient.clearTerminatedCalls(for: stickID)
        }
    }

    // MARK: - Helpers

    private func runHardwareAction(stickID: String, label: String, work: @escaping @Sendable () async throws -> Void) {
        isBusyAction = true
        appendLog(to: stickID, level: .info, message: "执行：\(label)…")
        Task { [weak self] in
            guard let self else { return }
            do {
                try await work()
                self.appendLog(to: stickID, level: .ok, message: "完成：\(label)")
                self.showToast("已完成：\(label)")
                try? await Task.sleep(for: .milliseconds(600))
                await self.pollOnce(showSuccessToast: false)
            } catch {
                self.appendLog(to: stickID, level: .warn, message: "失败（\(label)）：\(error.localizedDescription)")
                self.showToast("失败：\(error.localizedDescription)")
            }
            self.isBusyAction = false
        }
    }

    func showToast(_ text: String) {
        withAnimation(.snappy(duration: 0.25)) {
            bannerMessage = text
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            await MainActor.run {
                if self?.bannerMessage == text {
                    withAnimation(.snappy(duration: 0.25)) {
                        self?.bannerMessage = nil
                    }
                }
            }
        }
    }

    func fetchStickSystemLogs(for id: String) {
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

    func revealAppLogs() {
        AppLogger.shared.revealLogDirectory()
    }

    private func appendLog(to id: String, level: DiagnosticLogEntry.Level, message: String) {
        AppLogger.shared.log(stickID: id, level: level.rawValue, message: message)
        updateStick(id) { stick in
            stick.logs.insert(DiagnosticLogEntry(date: Date(), level: level, message: message), at: 0)
            if stick.logs.count > 120 {
                stick.logs.removeLast(stick.logs.count - 120)
            }
        }
    }

    private func updateStick(_ id: String, mutate: (inout StickDevice) -> Void) {
        guard let idx = sticks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&sticks[idx])
    }

    private func applyDemoData() {
        updateStick(selectedStickID) { stick in
            stick.isConnected = true
            stick.isLiveHardware = false
            stick.transport = .mock
            stick.carrier = "中国联通 4G（模拟）"
            stick.modemState = "connected"
            stick.modemFailedReason = ""
            stick.ipAddress = "100.64.18.42"
            stick.latencyMs = 29
            stick.rf = RFMetrics(rsrp: -84, rsrq: -8, sinr: 17.6, band: "Band 3 · 1800 MHz", cellID: "0x04A21F", pci: 214, networkType: "LTE")
        }
    }

    private func tickDemoTelemetry() {
        let now = Date()
        for idx in sticks.indices where sticks[idx].isConnected && !sticks[idx].airplaneMode {
            let down = max(0.5, 26.0 + Double.random(in: -8.0...12.0))
            let up = max(0.2, down * Double.random(in: 0.25...0.38))
            sticks[idx].currentDownloadMbps = (down * 10).rounded() / 10
            sticks[idx].currentUploadMbps = (up * 10).rounded() / 10
            sticks[idx].rf.rsrp = min(-72, max(-112, sticks[idx].rf.rsrp + Int.random(in: -1...1)))
            sticks[idx].trafficHistory.append(TrafficSample(timestamp: now, downloadMbps: down, uploadMbps: up))
            if sticks[idx].trafficHistory.count > 36 {
                sticks[idx].trafficHistory.removeFirst(sticks[idx].trafficHistory.count - 36)
            }
        }
    }

    private static func parseSMSTimestamp(_ raw: String) -> Date {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "--" else { return Date() }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: trimmed) { return d }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }
        return Date()
    }

    private func mergeSMSThreads(stickID: String, live: [LiveSMSItem], archived: [HTTPArchivedSMS]) -> [SMSThread] {
        var dedup: [String: SMSMessage] = [:]
        var contactMap: [String: String] = [:]

        for item in archived {
            let key = item.key.isEmpty ? "\(item.number)|\(item.timestamp)|\(item.text)" : item.key
            let incoming = item.state.lowercased() != "sent"
            let date = Self.parseSMSTimestamp(item.timestamp.isEmpty ? (item.savedAt ?? "") : item.timestamp)
            let isRead = !incoming || readSMSKeys.contains("\(stickID)|\(key)")
            dedup[key] = SMSMessage(
                sender: incoming ? item.number : "我",
                body: item.text,
                date: date,
                isIncoming: incoming,
                isRead: isRead,
                storageKey: key,
                modemSMSID: item.id
            )
            contactMap[key] = item.number
        }

        for item in live {
            let key = "\(item.number)|\(item.timestamp)|\(item.text)"
            let incoming = item.state.lowercased() != "sent"
            let date = Self.parseSMSTimestamp(item.timestamp)
            let isRead = !incoming || readSMSKeys.contains("\(stickID)|\(key)")
            dedup[key] = SMSMessage(
                sender: incoming ? item.number : "我",
                body: item.text,
                date: date,
                isIncoming: incoming,
                isRead: isRead,
                storageKey: key,
                modemSMSID: item.id
            )
            contactMap[key] = item.number
        }

        var grouped: [String: [SMSMessage]] = [:]
        for (key, msg) in dedup {
            let contact = contactMap[key] ?? msg.sender
            grouped[contact, default: []].append(msg)
        }
        return grouped.map { contact, msgs in
            SMSThread(
                contact: contact,
                displayName: contact,
                messages: msgs.sorted { $0.date < $1.date }
            )
        }.sorted { ($0.lastMessage?.date ?? .distantPast) > ($1.lastMessage?.date ?? .distantPast) }
    }

    // MARK: - Initial Inventory (Matches README.md 1917 & 1679)

    private static func makeInitialSticks() -> [StickDevice] {
        [
            makePlaceholderStick(id: "1917", nickname: "主力", accent: "blue"),
            makePlaceholderStick(id: "1679", nickname: "备用", accent: "teal")
        ]
    }

    private static func makePlaceholderStick(id: String, nickname: String, accent: String = "indigo") -> StickDevice {
        let now = Date()
        return StickDevice(
            id: id,
            label: id,
            nickname: nickname,
            accentHex: accent,
            adbSerial: nil,
            boardID: "",
            isLiveHardware: false,
            boardHint: "MSM8916 OpenStick",
            firmwareVersion: "Debian 12 arm64",
            modemRevision: "—",
            kernelVersion: "Linux 6.4",
            uptimeSeconds: 0,
            cpuMHz: 0,
            diskSummary: "—",
            isConnected: false,
            transport: .disconnected,
            modemState: "unknown",
            modemFailedReason: "",
            registrationState: "",
            operatorCode: "",
            dataEnabled: false,
            dataRoaming: true,
            supportedBands: ["B1", "B3", "B5"],
            activeUSBFunctions: [],
            carrier: "等待连接",
            apn: "自动",
            ipAddress: "—",
            managementIP: "192.168.68.1",
            wifiIP: "10.42.0.1",
            latencyMs: 0,
            airplaneMode: false,
            preferAsMacPrimaryRoute: false,
            socks5Running: false,
            socks5Port: 10808,
            homeSubnets: [],
            homeRoutingMode: .splitHomeOnly,
            homeDNSServer: "",
            homeDNSSuffixes: [],
            vpnStatusSummary: "未启用",
            wgInstalled: false,
            wgConfigured: false,
            wgActive: false,
            wgEgressMode: .off,
            wgConfigPreview: "",
            liveCalls: [],
            imei: "",
            ownNumber: "",
            iccid: "",
            imsi: "",
            simOperatorName: "",
            earfcn: 0,
            tac: "",
            currentBands: [],
            allowedMode: "",
            ledsMuted: false,
            todayUsedMB: 0,
            sessionUsedMB: 0,
            dailyTraffic: [],
            mssClampingActive: false,
            flashGuardEnabled: false,
            sshWeakPasswordWarn: false,
            webPIN: "",
            powerSource: "unknown",
            systemTimeDriftSec: 0,
            smsArchiveCount: 0,
            webhookURL: "",
            webhookKind: "bark",
            autoCleanSIMSlots: false,
            lpacInstalled: false,
            euiccMessage: "需安装 lpac 并插入兼容 eUICC 卡。",
            backupStatus: ModemBackupStatus(isBackedUp: false, partitionCount: 0, directoryURL: nil, updatedAt: nil),
            wifiRole: .off,
            connectedSTASSID: "",
            usbProtocol: .cdcNCM,
            workMode: .hybrid,
            activeSIMSlot: 1,
            supportsDualSIMSwitch: false,
            agentSyncState: .unknown,
            installedAgentSHA: "",
            agentCapabilities: [],
            hasSoundCard: false,
            voiceEmergencyOnly: true,
            temperatureC: 0,
            memoryUsedMB: 0,
            memoryTotalMB: 372,
            monthlyUsedGB: 0,
            monthlyLimitGB: UserDefaults.standard.double(forKey: "mysticks.quota.\(id)") > 0 ? UserDefaults.standard.double(forKey: "mysticks.quota.\(id)") : 60,
            currentDownloadMbps: 0,
            currentUploadMbps: 0,
            rf: RFMetrics(rsrp: -140, rsrq: 0, sinr: 0, band: "—", cellID: "—", pci: 0, networkType: "—"),
            hotspot: HotspotConfig(enabled: false, ssid: "4G-WIFI", password: "", channel: 6, connectedClients: []),
            voiceCapability: .untested,
            smsThreads: [],
            trafficHistory: [TrafficSample(timestamp: now, downloadMbps: 0, uploadMbps: 0)],
            logs: [
                DiagnosticLogEntry(date: now, level: .info, message: "正在等待设备连接…")
            ]
        )
    }
}
