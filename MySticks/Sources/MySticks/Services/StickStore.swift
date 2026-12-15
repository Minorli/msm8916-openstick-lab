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
    var autoSyncAgentOnPlug = !UserDefaults.standard.bool(forKey: "mysticks.noAutoSync") {
        didSet { UserDefaults.standard.set(!autoSyncAgentOnPlug, forKey: "mysticks.noAutoSync") }
    }
    private var fullProbes: [String: Date] = [:]
    private var configRead = Set<String>()
    private var archiveRevision: [String: UInt64] = [:]
    private var epoch = 0
    private var linkChange = Date()
    private var lastRouteChange = Date.distantPast
    var enableStandby = false
    var autoRouteOwner: String?
    var autoBudgetMB = 500
    private var autoStartMB: Double = 0
    private var healthFailures = 0
    private var lastPrimarySequence: UInt64 = 0
    var positions: [String: [PositionResult]] = [:]
    var measuring = false
    var assistantNote = ""
    var dnsResult = ""
    private let inspector = PathInspector()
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
    private var updatingID: String?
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

    init(startServices: Bool = true) {
        let initial = StickStore.makeInitialSticks()
        self.sticks = initial
        self.selectedStickID = initial[0].id
        guard startServices else { return }
        self.adbAvailable = bridge.findADBPath() != nil
        self.bundledPayload = AgentPayloadLocator.locate()
        self.bundledAgentManifest = bundledPayload?.manifest
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        AppLogger.shared.log(stickID: "Mac", level: "INFO", message: "启动 MySticks \(version)，内置 stickd \(bundledAgentManifest?.agentVersion ?? "未找到")")
        let migrated = readSMSKeys.map { key in
            let parts = key.split(separator: "|", maxSplits: 1)
            guard parts.count == 2, parts[1].contains("|") else { return key }
            return "\(parts[0])|\(DeviceIdentity.digest(String(parts[1])))"
        }
        readSMSKeys = Set(migrated)
        UserDefaults.standard.set(migrated, forKey: "mysticks.readSMSKeys")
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
                self.linkChange = Date()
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
        guard !isBusyAction && !isScanningWiFi && runningSpeedTestRegion == nil else { showToast("请等待当前操作完成"); return }
        epoch += 1
        autoRouteOwner = nil
        enableStandby = false
        autoSwitch4GOnWiFiLoss = false
        healthFailures = 0
        lastHTTPByteSample.removeAll()
        positions.removeAll()
        stopCallDurationTimer()
        fullProbes.removeAll()
        configRead.removeAll()
        archiveRevision.removeAll()
        sticks = Self.makeInitialSticks()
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
        guard !demoModeEnabled && !isRefreshingLive && updatingID == nil else { return }
        let generation = epoch
        isRefreshingLive = true
        defer { isRefreshingLive = false }

        if macServiceOrder.isEmpty || showSuccessToast { macServiceOrder = await bridge.fetchMacServiceOrder() }

        do {
            let devices = try await bridge.listDevices()
            adbAvailable = true

            var seenIDs = Set<String>()
            guard generation == epoch else { return }
            for dev in devices {
                guard devices.filter({ $0.serial == dev.serial }).count == 1 else { continue }
                let id = String(dev.serial.dropFirst("openstick-".count))
                let port = bridge.localAgentPort(for: id, serial: dev.serial)
                if let old = sticks.first(where: { $0.id == id && $0.isConnected && $0.adbSerial == dev.serial }),
                   !showSuccessToast, Date().timeIntervalSince(fullProbes[id] ?? .distantPast) < 120,
                   await enrichFromStickdHTTP(stickID: id, localPort: port, usbIP: old.managementIP) {
                    seenIDs.insert(id)
                    continue
                }
                guard generation == epoch else { return }
                do {
                    let snap = try await bridge.probeStick(serial: dev.serial)
                    guard generation == epoch else { return }
                    let key = "mysticks.board.\(id)"
                    let digest = DeviceIdentity.board(snap.boardID)
                    if let saved = UserDefaults.standard.string(forKey:key), saved != digest {
                        showToast("设备板号与已配对记录不符")
                        continue
                    }
                    UserDefaults.standard.set(digest, forKey:key)
                    seenIDs.insert(id)
                    fullProbes[id] = Date()
                    applyLiveSnapshot(snap)
                    if snap.agentServiceActive && updatingID != id {
                        await bridge.ensureAgentForward(serial: dev.serial, localPort: port)
                        _ = await enrichFromStickdHTTP(stickID: id, localPort: port, usbIP: snap.usbIP)
                    }
                } catch {
                    appendLog(to: selectedStickID, level: .warn, message: "设备核验失败")
                }
            }
            guard generation == epoch else { return }

            // Mark sticks not present in current ADB scan as disconnected
            for idx in sticks.indices {
                let id = sticks[idx].id
                if !seenIDs.contains(id) && sticks[idx].isLiveHardware {
                    archiveRevision[id] = nil
                    configRead.remove(id)
                    sticks[idx].isConnected = false
                    sticks[idx].transport = .disconnected
                    sticks[idx].adbSerial = nil
                    sticks[idx].currentDownloadMbps = 0
                    sticks[idx].currentUploadMbps = 0
                }
            }

            evaluateAutomaticRoutes()
            if seenIDs.count == 1, let only = seenIDs.first, !selectedStick.isConnected {
                selectedStickID = only
            }
            if showSuccessToast {
                showToast(seenIDs.isEmpty ? "未检测到设备" : "已刷新（\(seenIDs.sorted().joined(separator: ", "))）")
            }
        } catch {
            for i in sticks.indices where sticks[i].isLiveHardware { sticks[i].isConnected = false; sticks[i].adbSerial = nil }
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

        if updatingID != snap.label {
            sticks[idx].installedAgentSHA = snap.agentRunningHealthSHA
            sticks[idx].agentCapabilities = snap.installedAgentManifest?.capabilities ?? []
            if let bundled = bundledPayload?.manifest {
                let state = bundled.state(device: snap.installedAgentManifest, active: snap.agentServiceActive,
                    disk: snap.agentDiskBinarySHA, running: snap.agentRunningHealthSHA, version: snap.agentRunningVersion)
                let syncKey = "\(snap.boardID)-\(bundled.effectiveBundleSHA)"
                let optedOut = snap.agentDisabled || UserDefaults.standard.bool(forKey: "mysticks.skip.\(snap.boardID)")
                if case .failed = sticks[idx].agentSyncState, state.needsAction, !wasDisconnected {
                    // Preserve the last actionable error across background polling.
                } else {
                    sticks[idx].agentSyncState = state
                }
                if !isBusyAction && state.needsAction && autoSyncAgentOnPlug && !optedOut &&
                    !autoSyncedBoardKeys.contains(syncKey) && sticks[idx].trialUntil == 0 {
                    deployOrUpgradeAgent(for: snap.label)
                }
            } else {
                sticks[idx].agentSyncState = .blocked("内置服务缺失或清单损坏，请打开完整的 MySticks.app")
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
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "试用\(mode.rawValue)") {
                try await self.httpClient.trial(NetworkPlan(work: mode.apiValue), for: id)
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
        let target = !stick.dataAllowed
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启蜂窝数据" : "关闭蜂窝数据") {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setCellularData(target, for: id)
            }
        } else {
            updateStick(id) { s in s.dataEnabled = target; s.dataAllowed = target }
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
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "切换 USB 为 \(proto.displayName)") {
                try await self.httpClient.switchUSB(proto, for: id)
            }
        } else {
            updateStick(id) { s in s.usbProtocol = proto }
            showToast("USB 协议已设为 \(proto.displayName)")
        }
    }

    func toggleHotspot(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.hotspot.enabled
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启 Wi-Fi 热点" : "关闭 Wi-Fi 热点") {
                try await self.httpClient.hotspot(target, for: id)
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
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "更新热点配置（\(trimmedSSID) / 信道 \(channel)）") {
                try await self.httpClient.hotspot(ssid: trimmedSSID, password: password, channel: channel, for: id)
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
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "设置 \(label)") {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setAPN(trimmed, for: id)
            }
        } else {
            updateStick(id) { s in s.apn = trimmed.isEmpty ? "自动" : trimmed }
            showToast("已设置 \(label)")
        }
    }

    func toggleAirplaneMode(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.airplaneMode
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启飞行模式" : "关闭飞行模式") {
                try await self.httpClient.setAirplane(target, for: id)
            }
        } else {
            updateStick(id) { s in s.airplaneMode = target }
            showToast(target ? "飞行模式已开启（演示）" : "飞行模式已关闭（演示）")
        }
    }

    func toggleSOCKS5Proxy(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.socks5Running
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            guard let serial = stick.adbSerial else { return }
            let port = id == "1679" ? 10809 : 10808
            runHardwareAction(stickID: id, label: "SOCKS5 · \(port)") {
                try await self.httpClient.setSOCKS5(enabled: target, for: id)
                try await self.bridge.forwardProxy(serial: serial, port: port, enabled: target)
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
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "切换 SIM 通路至「\(slotName)」并重载 ModemManager") {
                try await self.httpClient.switchSIM(slot, for: id)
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

    // MARK: - Wi-Fi STA Scanner & Client Connect

    func scanWiFiNetworks(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        isScanningWiFi = true
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            appendLog(to: id, level: .info, message: "正在扫描周围 2.4 GHz Wi-Fi 信号…")
            Task { [weak self] in
                guard let self else { return }
                do {
                    let list = try await self.httpClient.scan(for: id)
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
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "连接 Wi-Fi「\(ssid)」(STA 模式)") {
                try await self.httpClient.trial(NetworkPlan(standalone: "sta", ssid: ssid, password: password), for: id)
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

        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(
                stickID: id,
                label: "应用棒内分流模式（\(mode.rawValue)，\(cleaned.count) 条回家网段）"
            ) {
                try await self.httpClient.applyHomeRoutes(subnets: cleaned, mode: modeKey, dnsServer: dnsServer, suffixes: cleanedSuffixes, for: id)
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

    private func enrichFromStickdHTTP(stickID: String, localPort: Int, usbIP: String? = nil) async -> Bool {
        guard !demoModeEnabled, let previous = sticks.first(where: { $0.id == stickID }) else { return false }
        let generation = epoch
        do {
            let (st, baseURL) = try await httpClient.fetchStatus(for: stickID, localPort: localPort, boardID: previous.boardID, usbIP: usbIP)
            guard generation == epoch else { return false }
            let nowUnix = Int64(Date().timeIntervalSince1970)
            let drift = Int(nowUnix - st.systemTimeUnix)

            // P0.1: Auto-sync stick RTC clock whenever drift > 5 seconds (prevents WireGuard/TLS failures!)
            if abs(drift) > 5 && (st.trialUntil ?? 0) == 0 {
                try await httpClient.syncSystemTime(unix: nowUnix, for: stickID)
                appendLog(to: stickID, level: .ok, message: "检测到棒内无电池时钟偏差 \(drift)s，已自动对齐至 Mac 标准时间")
            }

            let wantsConfig = !configRead.contains(stickID) && baseURL.contains("127.0.0.1")
            let fetchedPIN = wantsConfig ? (try? await httpClient.fetchWebPIN(for: stickID)) ?? "" : ""
            let fetchedHook = wantsConfig ? try? await httpClient.fetchWebhookConfig(for: stickID) : nil
            let fetchedWG = wantsConfig ? try? await httpClient.fetchWireGuard(for: stickID) : nil
            guard generation == epoch else { return false }
            if wantsConfig && fetchedWG != nil && fetchedHook != nil && !fetchedPIN.isEmpty { configRead.insert(stickID) }
            let fetchArchive = archiveRevision[stickID] != st.archiveRevision || previous.smsArchiveCount != st.smsArchiveCount
            let archive = fetchArchive ? try? await httpClient.fetchSMSArchive(for: stickID) : nil
            let fetchedArchive = archive ?? []
            let initial = archiveRevision[stickID] == nil
            var report = previous.paths
            if Date().timeIntervalSince(report.checked) > 12 || previous.managementIP != st.usbIP ||
               previous.trialUntil != (st.trialUntil ?? 0) || previous.homeSubnets != st.homeSubnets ||
               previous.homeRoutingMode != (st.homeRoutingMode == "full" ? .full4GAndHome : .splitHomeOnly) {
                report = await inspector.measure(usb: st.usbIP, target: PathReport.homeTarget(st.homeDNSServer, st.homeSubnets))
            }
            guard generation == epoch else { return false }
            if archive != nil { archiveRevision[stickID] = st.archiveRevision }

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
            if let prev = lastHTTPByteSample[stickID], previous.simKey == st.simKey,
               previous.trafficWarning == (st.trafficWarning ?? "") {
                let dt = max(0.5, nowDate.timeIntervalSince(prev.date))
                if st.rxBytesTotal >= prev.rx && st.txBytesTotal >= prev.tx {
                    httpDlMbps = Double(st.rxBytesTotal - prev.rx) * 8.0 / dt / 1_000_000.0
                    httpUlMbps = Double(st.txBytesTotal - prev.tx) * 8.0 / dt / 1_000_000.0
                }
            }
            lastHTTPByteSample[stickID] = (st.rxBytesTotal, st.txBytesTotal, nowDate)

            updateStick(stickID) { s in
                s.lastUpdate = nowDate
                s.paths = report
                s.simKey = st.simKey ?? ""
                s.archiveError = st.archiveError ?? ""
                s.trafficWarning = st.trafficWarning ?? ""
                s.networkEvents = st.events ?? []
                s.airplaneMode = st.airplane ?? false
                s.dataAllowed = st.dataAllowed ?? false
                s.sequence = st.sequence ?? 0
                s.cellularReachable = st.cellularReachable
                s.homeReachable = st.homeReachable
                s.wgHandshake = st.wgHandshake ?? 0
                s.trialUntil = st.trialUntil ?? 0
                s.standalone = st.standalone ?? ""
                s.wwanIPv6 = st.wwanIPv6 ?? ""
                s.temperatureC = st.temperature ?? 0
                s.sensorValues = [st.temperature.map { String(format:"%.1f °C", $0) },
                                  st.voltage.map { String(format:"%.2f V", $0) },
                                  st.current.map { String(format:"%.2f A", $0) }].compactMap { $0 }.joined(separator:"  ·  ")
                s.uptimeSeconds = st.uptimeSeconds
                s.modemState = st.modemState
                s.modemFailedReason = st.modemFailedReason
                s.carrier = st.operatorName.isEmpty ? st.modemState : st.operatorName
                s.memoryUsedMB = st.memUsedMB
                s.cpuMHz = st.cpuMHz
                s.apn = st.apn
                s.activeSIMSlot = st.activeSIMSlot
                s.supportsDualSIMSwitch = st.supportsSIMSwitch
                s.supportedBands = st.supportedBands
                s.voiceEmergencyOnly = st.voiceEmergencyOnly
                s.ipAddress = st.wwanIP
                s.managementIP = st.usbIP
                s.wifiIP = st.wifiIP
                s.wifiRole = st.wifiRole == "ap" ? .hotspotAP : (st.wifiRole == "sta" ? .clientSTA : .off)
                s.connectedSTASSID = st.connectedSTASSID
                s.hotspot.enabled = st.wifiEnabled
                s.hotspot.ssid = st.wifiSSID
                s.hotspot.channel = st.wifiChannel
                s.hotspot.connectedClients = st.wifiClients.map { ConnectedClient(name:$0.name, ipAddress:$0.ipAddress, signalRSSI:$0.signalRSSI) }
                s.socks5Running = st.socks5Running
                s.socks5Port = stickID == "1679" ? 10809 : 10808
                s.standby = st.homeRoutingMode == "reserve"
                s.homeRoutingMode = st.homeRoutingMode == "full" ? .full4GAndHome : .splitHomeOnly
                s.homeSubnets = st.homeSubnets
                s.freshRF = (st.rsrp ?? 0) < 0 && (st.rsrq ?? 0) < 0 && st.sinr != nil
                s.rf.networkType = st.accessTech.uppercased()
                s.iccid = st.iccid ?? ""
                s.imsi = st.imsi ?? ""
                s.ownNumber = st.ownNumber ?? ""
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
                if archive != nil { s.smsThreads = mergedThreads }
                if !fetchedPIN.isEmpty { s.webPIN = fetchedPIN }
                if let h = fetchedHook {
                    s.webhookURL = h.webhookURL
                    s.webhookKind = h.webhookKind
                    s.webhookFilter = h.webhookFilter ?? ""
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
                    appendLog(to: stickID, level: .info, message: "收到来电")
                }
            }

            for item in fetchedArchive where item.state == "received" {
                if seenIncomingSMSKeys.insert(stickID + item.key).inserted && !initial {
                    let msg = SMSMessage(sender: item.number, body: item.text, date: Self.parseSMSTimestamp(item.timestamp), isIncoming: true, isRead: false)
                    let age = Date().timeIntervalSince(msg.date)
                    SMSNotifier.shared.postIncomingSMS(sender: item.number, body: item.text, otp: (0...300).contains(age) ? msg.extractedOTP : nil)
                }
            }
            return true
        } catch {
            return false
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
        runHardwareAction(stickID: id, label: "切换出口为\(mode.rawValue)") {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.trial(NetworkPlan(wg: mode.apiValue), for: id)
        }
    }

    func saveWebhook(url: String, kind: String, filter: String, autoClean: Bool, for id: String) {
        runHardwareAction(stickID: id, label: "保存短信远程转发与 SIM 自动清理设置") {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.saveWebhookConfig(url: url, kind: kind, filter: filter, autoClean: autoClean, for: id)
        }
    }

    func refreshEUICCInfo(for id: String) {
        guard !demoModeEnabled else { return }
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

        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            if stick.isSIMMissing {
                showToast("当前棒子未检测到 SIM 卡（sim-missing），无法发短信")
                return
            }
            runHardwareAction(stickID: stickID, label: "发送短信至 \(contact)") {
                await self.ensureHTTPChannel(for: stickID)
                try await self.httpClient.sendSMS(number: contact, text: trimmed, for: stickID)
            }
        }

        guard demoModeEnabled else { return }
        let msg = SMSMessage(sender: "我", body: trimmed, date: Date(), isIncoming: false, isRead: true)
        updateStick(stickID) { s in
            if let idx = s.smsThreads.firstIndex(where: { $0.contact == contact }) {
                s.smsThreads[idx].messages.append(msg)
            } else {
                s.smsThreads.insert(SMSThread(contact: contact, displayName: displayName ?? contact, messages: [msg]), at: 0)
            }
        }
    }

    func deleteSMS(_ message: SMSMessage, for stickID: String, archiveOnly: Bool = false) {
        guard let stick = sticks.first(where: { $0.id == stickID }) else { return }
        if stick.isLiveHardware, !demoModeEnabled, (!message.modemSMSID.isEmpty || !message.storageKey.isEmpty) {
            runHardwareAction(stickID: stickID, label: "删除短信") {
                await self.ensureHTTPChannel(for: stickID)
                try await self.httpClient.deleteSMS(id: archiveOnly ? "" : message.modemSMSID, key: message.storageKey, for: stickID)
            }
        }
        guard demoModeEnabled else { return }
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

        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            if stick.isSIMMissing {
                showToast("未插 SIM 卡（仅紧急呼叫模式），请插卡后或切演示模式测试")
                return
            }
            runHardwareAction(stickID: stick.id, label: "发起呼叫 \(clean)") {
                await self.ensureHTTPChannel(for: stick.id)
                _ = try await self.httpClient.dialCall(number: clean, for: stick.id)
            }
        }

        guard demoModeEnabled else { return }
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
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled, !stick.isSIMMissing {
            let label = call.map { "挂断 \($0.number)" } ?? "挂断所有通话"
            runHardwareAction(stickID: targetID, label: label) {
                await self.ensureHTTPChannel(for: targetID)
                try await self.httpClient.hangupCall(id: call?.id, for: targetID)
            }
        }
        stopCallDurationTimer()
    }

    func endCall() {
        hangupCall(nil, for: selectedStickID)
    }

    func sendDTMF(_ digit: String, for stickID: String) {
        guard !demoModeEnabled, let stick = sticks.first(where: { $0.id == stickID }),stick.isConnected,stick.isLiveHardware,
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

    // MARK: - Travel and recovery

    func startPlan(_ plan: NetworkPlan, id: String) {
        guard !demoModeEnabled else { showToast("演示模式不会修改设备"); return }
        if plan.route == "full", let device = sticks.first(where: {$0.id==id}),
           device.isRoaming || device.monthlyUsedGB >= device.monthlyLimitGB {
            showToast("漫游中或已达月预算，未应用全量预设")
            return
        }
        if !plan.gateway.isEmpty {
            let proposed = plan.gateway.split(separator:"/").first.map(String.init) ?? ""
            if sticks.contains(where: { $0.id != id && $0.isConnected && $0.managementIP == proposed }) {
                showToast("网段与另一只棒冲突")
                return
            }
        }
        if plan.route == "split" && !macWiFiOnline { showToast("请先连接 Wi-Fi"); return }
        runHardwareAction(stickID: id, label: plan.action == "start" ? "网络试用" : (plan.action == "confirm" ? "保留配置" : "恢复原设置")) {
            try await self.httpClient.trial(plan, for:id)
            await MainActor.run { self.updateStick(id) { $0.paths.checked = .distantPast } }
        }
    }

    func checkDomain(_ domain: String) {
        let device = selectedStick
        dnsResult = "正在检查…"
        Task {
            let result = await inspector.lookup(domain, networks:device.homeSubnets)
            if selectedStickID == device.id { dnsResult = result }
        }
    }

    func measurePosition(_ name: String, id: String) {
        guard !measuring, !demoModeEnabled else { return }
        measuring = true
        let gen = epoch
        Task {
            defer { measuring = false }
            var last: UInt64 = 0
            var samples: [String: PositionResult] = [:]
            for _ in 0..<32 {
                guard epoch == gen, let device = sticks.first(where: {$0.id == id && $0.isConnected}) else { return }
                if device.sequence != last && device.freshRF {
                    last = device.sequence
                    let key = "\(device.rf.band) · PCI \(device.rf.pci)"
                    var sample = samples[key] ?? PositionResult(name:name,cell:key)
                    sample.sinr.append(device.rf.sinr)
                    sample.rsrq.append(device.rf.rsrq)
                    sample.rsrp.append(device.rf.rsrp)
                    samples[key] = sample
                }
                try? await Task.sleep(for:.seconds(1))
            }
            guard epoch == gen else { return }
            positions[id,default:[]].append(contentsOf:samples.values)
            if samples.isEmpty { showToast("未获得有效射频样本") }
        }
    }

    private func evaluateAutomaticRoutes() {
        guard !demoModeEnabled, !isBusyAction, Date().timeIntervalSince(linkChange) > 7,
              Date().timeIntervalSince(lastRouteChange) > 25, sticks.allSatisfy({ !$0.isConnected || $0.trialUntil == 0 }) else { return }
        if activeConnectedStick?.paths.virtualRoute == true && autoRouteOwner == nil && (enableStandby || autoSwitch4GOnWiFiLoss) {
            assistantNote = "检测到 Mac 虚拟隧道，暂停自动接管"
            return
        }
        if enableStandby, let primary = sticks.first(where: {$0.id == "1917"}),
           let secondary = sticks.first(where: {$0.id == "1679" && $0.isConnected && $0.standby}),
           primary.dataAllowed && !primary.airplaneMode && !primary.standby {
            if primary.sequence != lastPrimarySequence {
                lastPrimarySequence = primary.sequence
                healthFailures = primary.cellularReachable == false || !primary.dataEnabled ? healthFailures + 1 : 0
            }
            if (!primary.isConnected || healthFailures >= 3), secondary.cellularReachable == true,
               secondary.dataEnabled && secondary.dataAllowed && secondary.registrationState.lowercased() == "home",
               secondary.trafficWarning.isEmpty && !secondary.simKey.isEmpty && secondary.lastUpdate.map({ Date().timeIntervalSince($0) < 15 }) == true,
               secondary.homeReachable == true && secondary.monthlyUsedGB < secondary.monthlyLimitGB {
                handOver(primary, secondary)
                return
            }
        }
        guard let device = activeConnectedStick, device.isLiveHardware, !device.standby else { return }
        if let owner = autoRouteOwner, let current = sticks.first(where: {$0.id == owner && $0.isConnected}) {
            if current.standby || current.homeRoutingMode != .full4GAndHome { autoRouteOwner = nil; return }
            let over = current.monthlyUsedGB * 1024 - autoStartMB >= Double(autoBudgetMB)
            if macWiFiOnline || !autoSwitch4GOnWiFiLoss || over || current.isRoaming || !current.trafficWarning.isEmpty {
                if over || current.isRoaming || !current.trafficWarning.isEmpty { autoSwitch4GOnWiFiLoss = false }
                verifyAutomaticRoute(current, full: false)
            }
            return
        }
        guard autoSwitch4GOnWiFiLoss && !macWiFiOnline && device.homeRoutingMode == .splitHomeOnly,
              device.dataAllowed && device.dataEnabled && device.registrationState.lowercased() == "home",
              !device.simKey.isEmpty && device.trafficWarning.isEmpty && !device.homeSubnets.isEmpty,
              device.cellularReachable == true && device.monthlyUsedGB < device.monthlyLimitGB else { return }
        verifyAutomaticRoute(device, full: true)
    }

    private func verifyAutomaticRoute(_ device: StickDevice, full: Bool) {
        lastRouteChange = Date()
        let id = device.id
        let target = PathReport.homeTarget(device.homeDNSServer, device.homeSubnets)
        let label = full ? "自动接管" : "恢复分流"
        runHardwareAction(stickID: id, label: label) {
            let before = await self.inspector.measure(usb: device.managementIP, target: target)
            guard !before.usb.isEmpty else { throw ADBError.commandFailed("USB 路由未就绪") }
            if full && (before.virtualRoute || (!before.internet.isEmpty && before.internet != before.usb)) {
                throw ADBError.commandFailed("检测到其他公网路由，保留现状")
            }
            try await self.httpClient.trial(NetworkPlan(route: full ? "full" : "split"), for: id)
            do {
                try await Task.sleep(for: .seconds(7))
                let after = await self.inspector.measure(usb: device.managementIP, target: target)
                let stillWanted = await MainActor.run { !full || (!self.macWiFiOnline && self.autoSwitch4GOnWiFiLoss) }
                guard stillWanted, after.viaUSB, (after.internet == after.usb) == full, (after.domestic == after.usb) == full else {
                    throw ADBError.commandFailed("实际路由未通过检查，正在回退")
                }
                try await self.httpClient.trial(NetworkPlan(action: "confirm"), for: id)
                await MainActor.run {
                    self.autoRouteOwner = full ? id : nil
                    self.autoStartMB = device.monthlyUsedGB * 1024
                    self.assistantNote = "\(device.label) 已\(label)"
                    self.lastRouteChange = Date()
                }
            } catch {
                try? await self.httpClient.trial(NetworkPlan(action: "rollback"), for: id)
                if full { await MainActor.run { self.autoSwitch4GOnWiFiLoss = false } }
                throw error
            }
        }
    }

    private func handOver(_ main: StickDevice, _ backup: StickDevice) {
        lastRouteChange = Date()
        healthFailures = 0
        let mode = main.homeRoutingMode == .full4GAndHome || !macWiFiOnline ? "full" : "split"
        runHardwareAction(stickID: backup.id, label: "备用棒接管") {
            try await self.httpClient.trial(NetworkPlan(route:mode),for:backup.id)
            if main.isConnected {
                try await self.httpClient.trial(NetworkPlan(route:"reserve"),for:main.id)
            }
            try await Task.sleep(for:.seconds(7))
            let report = await self.inspector.measure(usb:backup.managementIP,target:PathReport.homeTarget(backup.homeDNSServer,backup.homeSubnets))
            guard report.viaUSB && (mode != "full" || (report.usb == report.internet && report.usb == report.domestic)) else {
                try? await self.httpClient.trial(NetworkPlan(action:"rollback"),for:backup.id)
                if main.isConnected { try? await self.httpClient.trial(NetworkPlan(action:"rollback"),for:main.id) }
                throw ADBError.commandFailed("备用路径未通过验证，自动回退")
            }
            try await self.httpClient.trial(NetworkPlan(action:"confirm"),for:backup.id)
            if main.isConnected { try await self.httpClient.trial(NetworkPlan(action:"confirm"),for:main.id) }
            await MainActor.run {
                self.selectedStickID = backup.id
                self.enableStandby = false
                self.assistantNote = "已切换到备用棒，请确认后再切回"
            }
        }
    }

    // MARK: - Helpers

    private func runHardwareAction(stickID: String, label: String, work: @escaping @Sendable () async throws -> Void) {
        guard !demoModeEnabled, !isBusyAction, sticks.contains(where: {
            $0.id == stickID && $0.isConnected && $0.isLiveHardware && $0.adbSerial != nil
        }) else { showToast("设备离线、演示中或已有操作进行中"); return }
        configRead.remove(stickID)
        fullProbes[stickID] = nil
        isBusyAction = true
        appendLog(to: stickID, level: .info, message: "执行：\(label)…")
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: stickID)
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

    func revealAppLogs() {
        AppLogger.shared.revealLogDirectory()
    }

    private func appendLog(to id: String, level: DiagnosticLogEntry.Level, message: String) {
        let message = message.replacingOccurrences(of: #"\+?\d{5,}"#, with: "••••", options: .regularExpression)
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
            stick.dataAllowed = true
            stick.dataEnabled = true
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
            let old = DeviceIdentity.digest("\(item.number)|\(item.timestamp)|\(item.text)")
            let isRead = !incoming || readSMSKeys.contains("\(stickID)|\(key)") || readSMSKeys.contains("\(stickID)|\(old)")
            dedup[key] = SMSMessage(
                sender: incoming ? item.number : "我",
                body: item.text,
                date: date,
                isIncoming: incoming,
                isRead: isRead,
                storageKey: key,
                modemSMSID: item.state == "sent" ? "" : item.id,
                sim: item.sim ?? "", delivery: item.delivery ?? ""
            )
            contactMap[key] = item.number
        }

        for item in live {
            let key = DeviceIdentity.digest("\(item.number)|\(item.timestamp)|\(item.text)")
            let incoming = item.state.lowercased() != "sent"
            let date = Self.parseSMSTimestamp(item.timestamp)
            let old = DeviceIdentity.digest("\(item.number)|\(item.timestamp)|\(item.text)")
            let isRead = !incoming || readSMSKeys.contains("\(stickID)|\(key)") || readSMSKeys.contains("\(stickID)|\(old)")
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
