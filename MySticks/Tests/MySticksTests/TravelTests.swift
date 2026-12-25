import Foundation
import Testing
@testable import MySticks

@Test func pathsAndPresets() {
    #expect(PathInspector.contains("172.16.0.0/16", "172.16.44.1"))
    #expect(!PathInspector.contains("172.16.0.0/16", "172.17.0.1"))
    #expect(PathReport.homeTarget("", ["172.16.0.0/16"]) == "172.16.0.1")
    #expect(!PathReport().viaUSB)
    #expect(TravelPreset.hotel.plan.route == "split")
    #expect(TravelPreset.global.plan.wg == "global")
    #expect(TravelPreset.inbox.plan.standalone == "inbox")
}

@Test @MainActor func clashTUNCoexistenceAndConflicts() {
    var stick = StickStore.makePlaceholderStick(id: "t-tun", nickname: "t")
    stick.monthlyLimitGB = 20
    stick.monthlyUsedGB = 2
    stick.systemTimeDriftSec = 0
    stick.paths = PathReport(
        checked: Date(),
        defaultInterface: "en0",
        internet: "utun8",
        domestic: "utun8",
        home: "en7",
        usb: "en7",
        target: "172.16.0.1"
    )
    // 1. Clean coexistence: Clash TUN on utun8 + Wi-Fi en0 + home directly on en7 (split)
    stick.wgActive = true
    stick.wgEgressMode = .homeOnly
    let coexist = L10n.$overrideLanguage.withValue(.zhHans) {
        MacChecks.items(for: stick).first { $0.id == "mac.route" }
    }
    #expect(coexist?.status == "ok")
    #expect(coexist?.detail.contains("并行") == true)
    #expect(stick.paths.viaUSB)
    #expect(!stick.paths.homeHijackedByTUN)
    #expect(stick.paths.hasOtherPhysicalDefault)

    // 2. Real conflict A: global WireGuard + active Clash TUN -> double proxy warn
    stick.wgEgressMode = .globalHome
    let doubleProxy = L10n.$overrideLanguage.withValue(.zhHans) {
        MacChecks.items(for: stick).first { $0.id == "mac.route" }
    }
    #expect(doubleProxy?.status == "warn")
    #expect(doubleProxy?.detail.contains("双重代理") == true)

    // 3. Real conflict B: Clash TUN hijacked home target -> warn
    stick.wgEgressMode = .homeOnly
    stick.paths.home = "utun8"
    let hijacked = L10n.$overrideLanguage.withValue(.zhHans) {
        MacChecks.items(for: stick).first { $0.id == "mac.route" }
    }
    #expect(stick.paths.homeHijackedByTUN)
    #expect(hijacked?.status == "warn")
    #expect(hijacked?.detail.contains("劫持") == true)

    // 4. Wi-Fi off + Clash TUN + stick providing physical default -> physicalDefaultIsUSB
    stick.paths.home = "en7"
    stick.paths.defaultInterface = "en7"
    #expect(stick.paths.physicalDefaultIsUSB)
    #expect(!stick.paths.hasOtherPhysicalDefault)
}

@Test @MainActor func routeMatchingAndDHCPPacketDetectionAndSleepGuard() {
    let splitPacket = """
    op = BOOTREPLY
    yiaddr = 10.191.17.233
    classless_static_route (classless_route): {172.16.0.0/24, 10.191.17.1; 10.8.0.0/24, 10.191.17.1}
    """
    let fullOpt3Packet = """
    op = BOOTREPLY
    yiaddr = 10.191.17.233
    router (ip_mult): {10.191.17.1}
    """
    let fullOpt121Packet = """
    op = BOOTREPLY
    yiaddr = 10.191.17.233
    classless_static_route (classless_route): {172.16.0.0/24, 10.191.17.1; 0.0.0.0/0, 10.191.17.1}
    """
    #expect(!PathInspector.packetContainsDefaultGateway(splitPacket))
    #expect(PathInspector.packetContainsDefaultGateway(fullOpt3Packet))
    #expect(PathInspector.packetContainsDefaultGateway(fullOpt121Packet))

    // Clash TUN active + Wi-Fi off + USB NCM got default route
    let fullWithTUN = PathReport(
        checked: Date(),
        defaultInterface: "en8",
        internet: "utun7",
        domestic: "utun7",
        home: "en8",
        usb: "en8",
        target: "172.16.0.1",
        usbHasDefaultLease: true
    )
    #expect(RouteCoordinator.routeMatches(fullWithTUN, full: true, requirePhysicalDefault: true))
    #expect(!RouteCoordinator.routeMatches(fullWithTUN, full: false, requirePhysicalDefault: false))

    // Hotel Wi-Fi still connected at L2 (en0 default) + user manually switched stick to Full 4G (lease has GW)
    let fullWithWiFiAbove = PathReport(
        checked: Date(),
        defaultInterface: "en0",
        internet: "utun7",
        domestic: "utun7",
        home: "en8",
        usb: "en8",
        target: "172.16.0.1",
        usbHasDefaultLease: true
    )
    #expect(!RouteCoordinator.routeMatches(fullWithWiFiAbove, full: true, requirePhysicalDefault: true))
    #expect(RouteCoordinator.routeMatches(fullWithWiFiAbove, full: true, requirePhysicalDefault: false))

    // Clean Split mode
    let splitClean = PathReport(
        checked: Date(),
        defaultInterface: "en0",
        internet: "utun7",
        domestic: "utun7",
        home: "en8",
        usb: "en8",
        target: "172.16.0.1",
        usbHasDefaultLease: false
    )
    #expect(RouteCoordinator.routeMatches(splitClean, full: false, requirePhysicalDefault: true))
    #expect(!RouteCoordinator.routeMatches(splitClean, full: true, requirePhysicalDefault: false))

    // Sleep guard pauses failover while sleeping
    let coord = RouteCoordinator()
    #expect(!coord.isSleeping)
    coord.willSleep()
    #expect(coord.isSleeping)
    coord.didWake()
    #expect(!coord.isSleeping)
}

@Test func wifiL3CaptiveEvaluationAndDebounceTracker() {
    #expect(PathInspector.evaluateCaptiveResponse("<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>\n__CODE__=200\n") == .ok)
    #expect(PathInspector.evaluateCaptiveResponse("<html><body>Hotel Login</body></html>\n__CODE__=200\n") == .captivePortal)
    #expect(PathInspector.evaluateCaptiveResponse("\n__CODE__=302\n") == .captivePortal)
    #expect(PathInspector.evaluateCaptiveResponse("\n__CODE__=000\n") == .unreachable)

    var tracker = WiFiL3HealthTracker()
    #expect(tracker.state == .healthy)
    // Single transient failure does not flap
    #expect(tracker.record(.unreachable) == .healthy)
    // Second consecutive failure declares Wi-Fi noInternet
    #expect(tracker.record(.unreachable) == .noInternet)
    // Single pass does not prematurely restore
    #expect(tracker.record(.ok) == .noInternet)
    // Second consecutive pass restores healthy
    #expect(tracker.record(.ok) == .healthy)

    // Captive portal detection (2 hits)
    #expect(tracker.record(.captivePortal) == .healthy)
    #expect(tracker.record(.captivePortal) == .captivePortal)
    tracker.reset(associated: false)
    #expect(tracker.state == .disconnected)
    tracker.reset(associated: true)
    #expect(tracker.state == .healthy)

    // English labels have no CJK
    L10n.$overrideLanguage.withValue(.en) {
        for s in [WiFiL3State.healthy, .captivePortal, .noInternet, .disconnected] {
            let hasCJK = s.label.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
            #expect(!hasCJK, "WiFiL3State.\(s) leaked CJK: \(s.label)")
        }
        let failoverAlert = RouteCoordinator.transitionAlert(stickLabel: "1917", full: true, wifiState: .noInternet, wifiInterface: "en0")
        let restoreAlert = RouteCoordinator.transitionAlert(stickLabel: "1917", full: false, wifiState: .healthy, wifiInterface: "en0")
        #expect(failoverAlert.title.contains("4G") && failoverAlert.body.contains("Cause:") && failoverAlert.body.contains("Action:"))
        #expect(restoreAlert.title.contains("Split") && restoreAlert.body.contains("Cause:") && restoreAlert.body.contains("Action:"))
    }
    L10n.$overrideLanguage.withValue(.zhHans) {
        let portalAlert = RouteCoordinator.transitionAlert(stickLabel: "1917", full: true, wifiState: .captivePortal, wifiInterface: "en0")
        let restoreAlert = RouteCoordinator.transitionAlert(stickLabel: "1917", full: false, wifiState: .healthy, wifiInterface: "en0")
        #expect(portalAlert.body.contains("原因：") && portalAlert.body.contains("动作：") && portalAlert.body.contains("网页认证"))
        #expect(restoreAlert.body.contains("原因：") && restoreAlert.body.contains("动作：") && restoreAlert.body.contains("仅内网分流"))
    }
}

@Test func hardwareIdentityAndPorts() {
    let bridge = ADBStickBridge()
    #expect(DeviceIdentity.board("0x10") != DeviceIdentity.board("0x11"))
    #expect(bridge.localAgentPort(for: "1917", serial: "") != bridge.localAgentPort(for: "1679", serial: ""))
}

@Test func positionNoise() {
    var p = PositionResult(name: "desk", cell: "a")
    p.sinr = [1, 10, 3, 7]
    p.rsrq = [-11,-9,-10]
    #expect(p.median == 5)
    #expect(p.score == 4)
}

@Test @MainActor func demoIsIsolated() {
    let store = StickStore(startServices: false)
    store.toggleDemoMode()
    #expect(store.demoModeEnabled)
    for stick in store.sticks {
        #expect(stick.adbSerial == nil)
        #expect(!stick.isLiveHardware)
        store.startPlan(TravelPreset.global.plan, id: stick.id)
        store.resetMonthlyTraffic(for: stick.id)
        store.saveWireGuard(config: "test", enabled: true, for: stick.id)
        #expect(!store.isBusyAction)
    }
}

@Test func rejectUnverifiedBackup() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    for p in ModemBackupVault.criticalPartitions {
        try Data([0]).write(to: folder.appendingPathComponent(p+".bin"))
    }
    #expect(ModemBackupVault.verify(folder, boardID: "fixture") == nil)
}

// Set only when running the optional, read-only USB acceptance test.
@Test func connectedDevice() async throws {
    guard let serial = ProcessInfo.processInfo.environment["MYSTICKS_TEST_SERIAL"] else { return }
    let bridge = ADBStickBridge()
    let snapshot = try await bridge.probeStick(serial: serial)
    let port = bridge.localAgentPort(for: snapshot.label, serial: serial)
    await bridge.ensureAgentForward(serial: serial, localPort: port)
    let http = StickHTTPClient()
    let (st, _) = try await http.fetchStatus(for: snapshot.label, localPort: port, boardID: snapshot.boardID)
    let expected = DeviceRegistry().records.first { $0.id == snapshot.label }?.remoteLabel ?? snapshot.label
    #expect(st.label == expected)
    #expect(st.smsItems.isEmpty)
    let messages = try await http.fetchSMSArchive(for: snapshot.label)
    #expect(messages.count == st.smsArchiveCount)
    #expect(st.deviceID == DeviceIdentity.board(snapshot.boardID))
    #expect(snapshot.agentServiceActive)
    #expect(snapshot.agentDiskBinarySHA == snapshot.agentRunningHealthSHA)
    #expect(snapshot.agentRunningHealthSHA == st.agentSHA256)
    #expect(snapshot.agentRunningVersion == st.agentVersion)
    #expect(snapshot.installedAgentManifest?.agentVersion == st.agentVersion)
    if let path = ProcessInfo.processInfo.environment["MYSTICKS_TEST_APP"] {
        let app = URL(fileURLWithPath: path).appendingPathComponent("Contents")
        let info = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any]
        #expect(plist?["CFBundleShortVersionString"] as? String == st.agentVersion)
        let dir = app.appendingPathComponent("Resources/agent")
        let manifest = try JSONDecoder().decode(AgentManifest.self, from: Data(contentsOf: dir.appendingPathComponent("manifest.json")))
        let binary = try Data(contentsOf: dir.appendingPathComponent("stickd-linux-arm64"))
        let installer = try Data(contentsOf: dir.appendingPathComponent("install-update.sh"))
        #expect(BundledAgentPayload.checksum(binary) == st.agentSHA256)
        #expect(BundledAgentPayload.checksum(binary + installer) == manifest.effectiveBundleSHA)
        let state = manifest.state(device: snapshot.installedAgentManifest, active: snapshot.agentServiceActive,
            disk: snapshot.agentDiskBinarySHA, running: snapshot.agentRunningHealthSHA, version: snapshot.agentRunningVersion)
        #expect(state == .upToDate(version: st.agentVersion, shaPrefix: String(st.agentSHA256.prefix(10))))
        #expect(!state.needsAction)
    }
}
