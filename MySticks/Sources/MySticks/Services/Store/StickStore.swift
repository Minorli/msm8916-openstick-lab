import AppKit
import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class StickStore {
    var sticks: [StickDevice] {
        didSet { syncMenuBarPresentation() }
    }
    var selectedStickID: String {
        didSet {
            syncMenuBarPresentation()
            if !demoModeEnabled, !selectedStickID.isEmpty {
                UserDefaults.standard.set(selectedStickID, forKey: "mysticks.selectedStickID")
            }
        }
    }
    var selectedSection: SidebarSection = .overview
    var showSpeedInMenuBar: Bool = UserDefaults.standard.object(forKey: "mysticks.menuSpeed") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showSpeedInMenuBar, forKey: "mysticks.menuSpeed")
            syncMenuBarPresentation()
        }
    }
    var smartAlertsEnabled: Bool = UserDefaults.standard.object(forKey: "mysticks.smartAlerts") as? Bool ?? true {
        didSet { UserDefaults.standard.set(smartAlertsEnabled, forKey: "mysticks.smartAlerts") }
    }
    var clashEnv: ClashEnvironmentStatus = ClashEnvironmentStatus()
    var clashTUNSyncEnabled: Bool = UserDefaults.standard.bool(forKey: "mysticks.clash.tunSync") {
        didSet { UserDefaults.standard.set(clashTUNSyncEnabled, forKey: "mysticks.clash.tunSync") }
    }
    var clashAutoFlushConnections: Bool = UserDefaults.standard.object(forKey: "mysticks.clash.autoFlush") as? Bool ?? true {
        didSet { UserDefaults.standard.set(clashAutoFlushConnections, forKey: "mysticks.clash.autoFlush") }
    }
    var clashControllerURL: String = UserDefaults.standard.string(forKey: "mysticks.clash.url") ?? ClashTUNCoordinator.defaultControllerURL {
        didSet { UserDefaults.standard.set(clashControllerURL, forKey: "mysticks.clash.url") }
    }
    var clashControllerSecret: String = "" {
        didSet {
            guard clashSecretPersistenceEnabled else { return }
            ClashTUNCoordinator.saveSecret(clashControllerSecret)
        }
    }
    @ObservationIgnored private var clashSecretPersistenceEnabled: Bool = false
    var canControlClashAPI: Bool { clashTUNSyncEnabled && clashEnv.detected }
    var portalAssistState: PortalAssistState = .idle
    @ObservationIgnored var portalAssistTask: Task<Void, Never>?
    var latencyAttribution: LatencyAttributionReport?
    var isRunningLatencyAttribution: Bool = false
    var homeHijackReport: HomeHijackReport?
    var isRunningHomeHijackAudit: Bool = false
    var appLanguage: AppLanguage = L10n.loadPersistedLanguage() {
        didSet {
            L10n.setLanguage(appLanguage)
            languageRevision &+= 1
            syncMenuBarPresentation()
        }
    }
    var languageRevision: Int = 0
    var cellLocation: [String: CellLocationReport] = [:]
    var isProbingCellLocation: Bool = false
    var smsCommandConfigs: [String: SMSCommandConfigModel] = [:]
    var dropzoneFiles: [String: DropzoneListResponse] = [:]
    var isLoadingDropzone: Bool = false
    var isUploadingDropzone: Bool = false
    var menuBarIconName: String = "cellularbars"
    var menuBarSpeedText: String? = nil
    var demoModeEnabled: Bool = false
    var isRefreshingLive: Bool = false
    var isBusyAction: Bool = false
    var adbAvailable: Bool = true
    var bannerMessage: String?
    var activeCallNumber: String?
    var activeCallDuration: Int = 0
    var selectedDiagnosticPreset: DiagnosticPreset = DiagnosticPreset(
        rawValue: UserDefaults.standard.string(forKey: "mysticks.diagPreset") ?? ""
    ) ?? .modemSummary {
        didSet { UserDefaults.standard.set(selectedDiagnosticPreset.rawValue, forKey: "mysticks.diagPreset") }
    }
    var diagnosticOutput: String = "选择诊断项后点击「运行」以获取设备信息。"
    var isRunningDiagnostic: Bool = false
    var scannedWiFiNetworks: [ScannedWiFiNetwork] = []
    var isScanningWiFi: Bool = false
    var macServiceOrder: [MacServiceOrderItem] = []
    var autoSyncAgentOnPlug = !UserDefaults.standard.bool(forKey: "mysticks.noAutoSync") {
        didSet { UserDefaults.standard.set(!autoSyncAgentOnPlug, forKey: "mysticks.noAutoSync") }
    }
    @ObservationIgnored var fullProbes: [String: Date] = [:]
    @ObservationIgnored var configRead = Set<String>()
    @ObservationIgnored var archiveRevision: [String: UInt64] = [:]
    @ObservationIgnored var epoch = 0
    /// Per-stick persisted preferences (backed by UserDefaults so each stick keeps its own settings across restarts).
    var perStickAutoFailover: [String: Bool] = [:]
    var perStickAutoBudgetMB: [String: Int] = [:]
    var perStickTestDomain: [String: String] = [:]
    var positions: [String: [PositionResult]] = [:]
    var measuring = false
    var assistantNote = ""
    var dnsResult = ""
    let routes = RouteCoordinator()
    let inspector = PathInspector()
    var autoSwitch4GOnWiFiLoss: Bool {
        get { autoFailoverEnabled(for: selectedStickID) }
        set { setAutoFailover(newValue, for: selectedStickID) }
    }
    var autoBudgetMB: Int {
        get { autoBudgetMB(for: selectedStickID) }
        set { setAutoBudgetMB(newValue, for: selectedStickID) }
    }
    var macWiFiAssociated: Bool = true
    var macWiFiInterface: String = "en0"
    var macWiFiL3State: WiFiL3State = .healthy
    var macWiFiOnline: Bool = true
    @ObservationIgnored private var wifiL3Tracker = WiFiL3HealthTracker()
    @ObservationIgnored private var lastWiFiL3ProbeAt: Date = .distantPast
    @ObservationIgnored private var isWiFiL3Probing: Bool = false
    var bundledAgentManifest: AgentManifest?
    var speedTestCN: HTTPSpeedTestResult?
    var speedTestGlobal: HTTPSpeedTestResult?
    var runningSpeedTestRegion: String?
    var stickSystemLogsOutput: String = ""
    var preflight: [String: PreflightReport] = [:]
    var preflightRunning: String?
    var isLoadingStickLogs: Bool = false

    let bridge = ADBStickBridge()
    let httpClient = StickHTTPClient()
    let wifiWatcher = MacWiFiPathWatcher()
    @ObservationIgnored var bundledPayload: BundledAgentPayload?
    var updatingID: String?
    @ObservationIgnored var autoSyncedBoardKeys: Set<String> = []
    @ObservationIgnored var seenIncomingSMSKeys: Set<String> = []
    @ObservationIgnored var readSMSKeys: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "mysticks.readSMSKeys") ?? [])
    @ObservationIgnored var seenIncomingCallKeys: Set<String> = []
    @ObservationIgnored var simulatedSMSAdded: Set<String> = []
    @ObservationIgnored var sleepObserver: NSObjectProtocol?
    @ObservationIgnored var wakeObserver: NSObjectProtocol?
    @ObservationIgnored var pollTask: Task<Void, Never>?
    @ObservationIgnored var callTimerTask: Task<Void, Never>?
    @ObservationIgnored var lastByteSample: [String: (rx: UInt64, tx: UInt64, date: Date)] = [:]
    @ObservationIgnored var lastHTTPByteSample: [String: (rx: UInt64, tx: UInt64, date: Date)] = [:]
    @ObservationIgnored private var isPollInFlight: Bool = false
    @ObservationIgnored private var isMainWindowVisible: Bool = false
    @ObservationIgnored private var isMenuBarPopoverVisible: Bool = false
    @ObservationIgnored private var lastPollCompletedAt: Date = .distantPast
    @ObservationIgnored let alertEngine = SmartAlertEngine()

    init(startServices: Bool = true) {
        let initial = StickStore.makeInitialSticks()
        self.sticks = initial
        let savedStick = UserDefaults.standard.string(forKey: "mysticks.selectedStickID")
        if let savedStick, initial.contains(where: { $0.id == savedStick }) {
            self.selectedStickID = savedStick
        } else {
            self.selectedStickID = initial[0].id
        }
        for stick in initial {
            loadPersistedStickPrefs(for: stick.id)
        }
        syncMenuBarPresentation()
        guard startServices else { return }
        self.clashControllerSecret = ClashTUNCoordinator.loadSecret()
        self.clashSecretPersistenceEnabled = true
        self.clashEnv = ClashTUNCoordinator.detectEnvironment()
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

    func setupSleepWakeObserver() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.routes.willSleep()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.routes.didWake()
                self.appendLog(to: self.selectedStickID, level: .info, message: L("Mac 已唤醒，正在重连设备…", "Mac woke from sleep; reconnecting sticks…"))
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

    func setupMacWiFiWatcher() {
        wifiWatcher.start { [weak self] associated, iface in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let wasAssociated = self.macWiFiAssociated
                self.macWiFiAssociated = associated
                if !iface.isEmpty { self.macWiFiInterface = iface }
                self.wifiL3Tracker.reset(associated: associated)
                self.macWiFiL3State = self.wifiL3Tracker.state
                self.macWiFiOnline = associated
                self.lastWiFiL3ProbeAt = .distantPast
                if wasAssociated != associated {
                    self.routes.linkChanged()
                }
            }
        }
    }

    /// Probes real L3 internet reachability directly through Mac's Wi-Fi interface (bypassing USB 4G & Clash TUN)
    /// so hotel Wi-Fi blackholes / expired Captive Portals automatically trigger 4G failover and auto-recover.
    func probeMacWiFiL3IfNeeded() {
        guard !demoModeEnabled, !routes.isSleeping, !isWiFiL3Probing,
              macWiFiAssociated, !macWiFiInterface.isEmpty else { return }
        let needsProbe = routes.ownsAutoFailover || sticks.contains(where: {
            $0.isConnected && $0.isLiveHardware && autoFailoverEnabled(for: $0.id)
        })
        guard needsProbe, Date().timeIntervalSince(lastWiFiL3ProbeAt) >= 15 else { return }
        isWiFiL3Probing = true
        lastWiFiL3ProbeAt = Date()
        let iface = macWiFiInterface
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.inspector.probeWiFiInternet(interface: iface)
            await MainActor.run {
                defer { self.isWiFiL3Probing = false }
                guard self.macWiFiAssociated && !self.routes.isSleeping else { return }
                let prev = self.macWiFiL3State
                let next = self.wifiL3Tracker.record(outcome)
                self.macWiFiL3State = next
                self.macWiFiOnline = self.macWiFiAssociated && next.isHealthy
                if prev != next {
                    let msg: String
                    switch next {
                    case .captivePortal:
                        msg = L("检测到 \(iface) 被网页认证拦截（Captive Portal），准备触发 4G 自动接管", "\(iface) captured by Captive Portal; triggering 4G failover")
                    case .noInternet:
                        msg = L("检测到 \(iface) 已连接但无外网连通性，准备触发 4G 自动接管", "\(iface) associated with no internet; triggering 4G failover")
                    case .healthy:
                        msg = L("检测到 \(iface) 外网连通性已恢复，准备恢复仅内网分流", "\(iface) internet reachability restored; ready to restore Split")
                    case .disconnected:
                        msg = L("Mac Wi-Fi 已断开", "Mac Wi-Fi disconnected")
                    }
                    self.appendLog(to: self.selectedStickID, level: next.isHealthy ? .ok : .warn, message: msg)
                    self.routes.l3StateConfirmed()
                    self.routes.evaluate(in: self)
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

    // MARK: - Menu Bar Presentation & UI Visibility

    var isInteractiveUIVisible: Bool {
        isMainWindowVisible || isMenuBarPopoverVisible || activeCallNumber != nil
    }

    var currentPollInterval: Duration {
        isInteractiveUIVisible ? .seconds(2.5) : .seconds(10)
    }

    func setMainWindowVisible(_ visible: Bool) {
        guard isMainWindowVisible != visible else { return }
        isMainWindowVisible = visible
        if visible { wakePollingIfStale() }
    }

    func setMenuBarPopoverVisible(_ visible: Bool) {
        guard isMenuBarPopoverVisible != visible else { return }
        isMenuBarPopoverVisible = visible
        if visible { wakePollingIfStale() }
    }

    private func wakePollingIfStale() {
        guard pollTask != nil, !isPollInFlight else { return }
        if Date().timeIntervalSince(lastPollCompletedAt) >= 2.0 {
            startPollingLoop()
        }
    }

    func syncMenuBarPresentation() {
        let stick = activeConnectedStick
        let nextIcon: String
        if let stick {
            if stick.airplaneMode {
                nextIcon = "airplane"
            } else if stick.hotspot.enabled {
                nextIcon = "personalhotspot"
            } else {
                nextIcon = "cellularbars"
            }
        } else {
            nextIcon = "cellularbars"
        }

        let nextSpeed: String?
        if showSpeedInMenuBar, let stick, !stick.airplaneMode {
            let mbps = stick.currentDownloadMbps
            nextSpeed = mbps >= 10 ? String(format: "%.0fM", mbps) : String(format: "%.1fM", mbps)
        } else {
            nextSpeed = nil
        }

        if menuBarIconName != nextIcon { menuBarIconName = nextIcon }
        if menuBarSpeedText != nextSpeed { menuBarSpeedText = nextSpeed }
    }

    // MARK: - Live Polling

    func refreshNow() {
        Task { [weak self] in
            await self?.pollOnce(showSuccessToast: true)
        }
    }

    func startPollingLoop() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.demoModeEnabled {
                    self.tickDemoTelemetry()
                } else {
                    await self.pollOnce(showSuccessToast: false)
                }
                try? await Task.sleep(for: self.currentPollInterval)
            }
        }
    }

    func pollOnce(showSuccessToast: Bool) async {
        guard !demoModeEnabled && !isPollInFlight && updatingID == nil else { return }
        let generation = epoch
        isPollInFlight = true
        if showSuccessToast { isRefreshingLive = true }
        defer {
            isPollInFlight = false
            lastPollCompletedAt = Date()
            if showSuccessToast { isRefreshingLive = false }
        }

        if macServiceOrder.isEmpty || showSuccessToast { macServiceOrder = await bridge.fetchMacServiceOrder() }

        do {
            let devices = try await bridge.listDevices()
            adbAvailable = true

            var seenIDs = Set<String>()
            guard generation == epoch else { return }
            for dev in devices {
                guard devices.filter({ $0.serial == dev.serial }).count == 1 else { continue }
                guard let id = DeviceRegistry().id(for: dev.serial) else { continue }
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
                        showToast(L("设备板号与已配对记录不符", "Board ID does not match paired record"))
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

            routes.evaluate(in: self)
            probeMacWiFiL3IfNeeded()
            if seenIDs.count == 1, let only = seenIDs.first, !selectedStick.isConnected {
                selectedStickID = only
            }
            if showSuccessToast {
                showToast(seenIDs.isEmpty ? L("未检测到设备", "No sticks detected") : L("已刷新（\(seenIDs.sorted().joined(separator: ", "))）", "Refreshed (\(seenIDs.sorted().joined(separator: ", ")))"))
            }
        } catch {
            for i in sticks.indices where sticks[i].isLiveHardware { sticks[i].isConnected = false; sticks[i].adbSerial = nil }
            adbAvailable = bridge.findADBPath() != nil
            if showSuccessToast {
                showToast(L("ADB 探测失败：\(error.localizedDescription)", "ADB probe failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }

    func applyLiveSnapshot(_ snap: LiveStickSnapshot) {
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

        if !snap.hostname.isEmpty && snap.hostname != "unknown" {
            sticks[idx].nickname = snap.hostname
        }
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

    func removePairing(_ item: PairedStick) async throws {
        guard !demoModeEnabled, !isBusyAction, (sticks.first(where: { $0.id == item.id })?.trialUntil ?? 0) == 0 else {
            throw ADBError.commandFailed(L("请先结束设备操作和网络试用", "Finish active operations and network trials first"))
        }
        isBusyAction = true
        defer { isBusyAction = false }
        epoch += 1
        try await bridge.forget(item)
        await httpClient.forget(item.id)
        fullProbes[item.id] = nil
        configRead.remove(item.id)
        archiveRevision[item.id] = nil
        sticks.removeAll { $0.id == item.id }
        if selectedStickID == item.id { selectedStickID = sticks[0].id }
    }

    func selectStick(_ id: String) {
        selectedStickID = id
    }

    func copyToClipboard(_ text: String, label: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let prefix = label ?? L("已复制", "Copied")
        showToast(L("\(prefix)：\(text)", "\(prefix): \(text)"))
    }

    // MARK: - Helpers

    func runHardwareAction(stickID: String, label: String, work: @escaping @Sendable () async throws -> Void) {
        guard !demoModeEnabled, !isBusyAction, sticks.contains(where: {
            $0.id == stickID && $0.isConnected && $0.isLiveHardware && $0.adbSerial != nil
        }) else { showToast(L("设备离线、演示中或已有操作进行中", "Device offline, in Demo Mode, or busy")); return }
        configRead.remove(stickID)
        fullProbes[stickID] = nil
        isBusyAction = true
        let localizedLabel = L10n.translateDynamic(label)
        appendLog(to: stickID, level: .info, message: L("执行：\(label)…", "Running: \(localizedLabel)…"))
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: stickID)
                try await work()
                self.appendLog(to: stickID, level: .ok, message: L("完成：\(label)", "Done: \(localizedLabel)"))
                self.showToast(L("已完成：\(label)", "Done: \(localizedLabel)"))
                try? await Task.sleep(for: .milliseconds(600))
                await self.pollOnce(showSuccessToast: false)
            } catch {
                let err = L10n.translateDynamic(error.localizedDescription)
                self.appendLog(to: stickID, level: .warn, message: L("失败（\(label)）：\(err)", "Failed (\(localizedLabel)): \(err)"))
                self.showToast(L("失败：\(err)", "Failed: \(err)"))
            }
            self.isBusyAction = false
        }
    }

    func showToast(_ text: String) {
        let display = L10n.translateDynamic(text)
        withAnimation(.snappy(duration: 0.25)) {
            bannerMessage = display
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            await MainActor.run {
                if self?.bannerMessage == display {
                    withAnimation(.snappy(duration: 0.25)) {
                        self?.bannerMessage = nil
                    }
                }
            }
        }
    }

    func revealAppLogs() {
        AppLogger.shared.revealLogDirectory()
    }

    func appendLog(to id: String, level: DiagnosticLogEntry.Level, message: String) {
        let message = message.replacingOccurrences(of: #"\+?\d{5,}"#, with: "••••", options: .regularExpression)
        AppLogger.shared.log(stickID: id, level: level.rawValue, message: message)
        updateStick(id) { stick in
            stick.logs.insert(DiagnosticLogEntry(date: Date(), level: level, message: message), at: 0)
            if stick.logs.count > 120 {
                stick.logs.removeLast(stick.logs.count - 120)
            }
        }
    }

    func updateStick(_ id: String, mutate: (inout StickDevice) -> Void) {
        guard let idx = sticks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&sticks[idx])
    }
}
