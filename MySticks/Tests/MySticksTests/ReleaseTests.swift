import Foundation
import Testing
@testable import MySticks

@Test func hotspotPasswordMatchesStickRules() {
    #expect(HotspotRules.problem(ssid: "Trip", password: "1234567") != nil)
    #expect(HotspotRules.problem(ssid: "Trip", password: "12345678") == nil)
    #expect(HotspotRules.problem(ssid: "Trip", password: "") == nil)
    #expect(HotspotRules.problem(ssid: "Trip", password: String(repeating: "ab", count: 32)) == nil)
    #expect(HotspotRules.problem(ssid: "Trip", password: String(repeating: "z", count: 64)) != nil)
    #expect(HotspotRules.problem(ssid: "", password: "") != nil)
}

@Test func euiccConfirmationFlag() {
    #expect(EUICCActivation.needsConfirmation("LPA:1$smdp.example.com$M$$1"))
    #expect(!EUICCActivation.needsConfirmation("LPA:1$smdp.example.com$M"))
    #expect(!EUICCActivation.needsConfirmation("LPA:1$smdp.example.com$M$1.2.3$0"))
}

@Test func processRunnerDrainsLargeOutput() throws {
    // 300 KB is several times a pipe buffer. The old polling loop stalled here until its timeout.
    let started = Date()
    let result = try ProcessRunner.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\\\000' a; echo done >&2"], timeout: 10)
    #expect(result.status == 0)
    #expect(result.stdout.count == 300_000)
    #expect(String(decoding: result.stderr, as: UTF8.self) == "done\n")
    #expect(Date().timeIntervalSince(started) < 5)
}

@Test func processRunnerTimesOut() {
    #expect(throws: ProcessRunnerError.self) {
        try ProcessRunner.run("/bin/sleep", ["5"], timeout: 0.3)
    }
}

@Test func preflightReportDecodesAndSummarizes() throws {
    let json = #"{"checked_at":1765756800,"ready":false,"items":[{"id":"hotspot","title":"热点加密","status":"fail","detail":"open","offline":true},{"id":"clock","title":"时钟","status":"warn","detail":"x","offline":true}]}"#
    let report = try JSONDecoder().decode(PreflightReport.self, from: Data(json.utf8))
    #expect(!report.ready)
    L10n.$overrideLanguage.withValue(.zhHans) {
        #expect(report.verdict == "1 项需处理")
    }
    L10n.$overrideLanguage.withValue(.en) {
        #expect(report.verdict == "1 issue(s) to fix")
    }
    #expect(report.items.map(\.id) == ["hotspot", "clock"])
}

@MainActor @Test func macChecksJoinTheStickChecklist() {
    var stick = StickStore.makePlaceholderStick(id: "t1", nickname: "t")
    stick.isLiveHardware = true
    stick.monthlyLimitGB = 20
    stick.monthlyUsedGB = 19
    stick.systemTimeDriftSec = 3
    var items = MacChecks.items(for: stick)
    #expect(items.first { $0.id == "mac.quota" }?.status == "warn")
    #expect(items.first { $0.id == "mac.usb" }?.status == "unknown")
    stick.paths.checked = Date()
    stick.paths.defaultInterface = "en7"
    stick.monthlyUsedGB = 2
    items = MacChecks.items(for: stick)
    #expect(items.first { $0.id == "mac.usb" }?.status == "fail")
    #expect(MacChecks.verdict(items).ready == false)
    stick.paths.usb = "en7"
    L10n.$overrideLanguage.withValue(.zhHans) {
        #expect(MacChecks.verdict(MacChecks.items(for: stick)) == (true, "可出发"))
    }
    L10n.$overrideLanguage.withValue(.en) {
        #expect(MacChecks.verdict(MacChecks.items(for: stick)) == (true, "Ready to Travel"))
    }
    stick.paths.usb = ""
    stick.usbProtocol = .adbOnly
    #expect(MacChecks.items(for: stick).first { $0.id == "mac.usb" }?.status == "ok")
}

@MainActor @Test func capabilitiesGateLiveSticksOnly() {
    var stick = StickStore.makePlaceholderStick(id: "t2", nickname: "t")
    stick.isLiveHardware = false
    #expect(stick.supports("auth.rotate"))
    stick.isLiveHardware = true
    stick.agentCapabilities = ["preflight.v1"]
    #expect(stick.supports("preflight.v1") && !stick.supports("auth.rotate"))
}

@MainActor @Test func menuBarPresentationTracksStateChanges() {
    let store = StickStore(startServices: false)
    store.showSpeedInMenuBar = true
    #expect(store.menuBarIconName == "cellularbars")
    #expect(store.menuBarSpeedText == nil)

    store.updateStick(store.selectedStickID) { stick in
        stick.isConnected = true
        stick.hotspot.enabled = true
        stick.currentDownloadMbps = 1.4
    }
    #expect(store.menuBarIconName == "personalhotspot")
    #expect(store.menuBarSpeedText == "1.4M")

    store.updateStick(store.selectedStickID) { stick in
        stick.currentDownloadMbps = 14.8
    }
    #expect(store.menuBarSpeedText == "15M")

    store.updateStick(store.selectedStickID) { stick in
        stick.airplaneMode = true
    }
    #expect(store.menuBarIconName == "airplane")
    #expect(store.menuBarSpeedText == nil)

    store.updateStick(store.selectedStickID) { stick in
        stick.airplaneMode = false
    }
    store.showSpeedInMenuBar = false
    #expect(store.menuBarSpeedText == nil)
}

@MainActor @Test func pollingIntervalSlowsWhenUIIsHidden() {
    let store = StickStore(startServices: false)
    #expect(!store.isInteractiveUIVisible)
    #expect(store.currentPollInterval == .seconds(10))

    store.setMainWindowVisible(true)
    #expect(store.isInteractiveUIVisible)
    #expect(store.currentPollInterval == .seconds(2.5))

    store.setMainWindowVisible(false)
    #expect(store.currentPollInterval == .seconds(10))

    store.setMenuBarPopoverVisible(true)
    #expect(store.currentPollInterval == .seconds(2.5))

    store.setMenuBarPopoverVisible(false)
    #expect(store.currentPollInterval == .seconds(10))
}

@MainActor @Test func basebandBootingGraceWindow() {
    var stick = StickStore.makePlaceholderStick(id: "t3", nickname: "wifi-1917")
    stick.isConnected = true
    stick.isLiveHardware = true
    stick.modemState = "failed"
    stick.modemFailedReason = "sim-missing"
    stick.uptimeSeconds = 25
    #expect(stick.isSIMMissing)
    #expect(stick.isBasebandBooting)

    stick.uptimeSeconds = 100
    #expect(stick.isSIMMissing)
    #expect(!stick.isBasebandBooting)

    stick.uptimeSeconds = 20
    stick.modemState = "connected"
    stick.modemFailedReason = "none"
    #expect(!stick.isSIMMissing)
    #expect(!stick.isBasebandBooting)
}

@Test func smartAlertsThermalAndQuotaAndBurst() {
    let engine = SmartAlertEngine()
    let t0 = Date(timeIntervalSince1970: 1_765_756_800)

    func snap(
        tempC: Double? = 50,
        usedGB: Double = 1,
        limitGB: Double = 20,
        bytes: UInt64 = 10_000_000,
        full4G: Bool = false,
        wifi: Bool = true,
        roaming: Bool = false,
        rsrp: Int = -95,
        wgDown: Bool = false
    ) -> SmartAlertEngine.Snapshot {
        SmartAlertEngine.Snapshot(
            stickID: "wifi-1917",
            label: "wifi-1917",
            simKey: "sim-1",
            temperatureC: tempC,
            monthlyUsedGB: usedGB,
            monthlyLimitGB: limitGB,
            totalCellularBytes: bytes,
            dataEnabled: true,
            isRoaming: roaming,
            rsrp: rsrp,
            freshRF: true,
            homeRoutingMode: full4G ? .full4GAndHome : .splitHomeOnly,
            macWiFiOnline: wifi,
            wgConfigured: true,
            wgActive: true,
            homeReachable: wgDown ? false : true
        )
    }

    // Thermal requires 30s sustain
    #expect(engine.evaluate(snap(tempC: 79.0), now: t0).isEmpty)
    #expect(engine.evaluate(snap(tempC: 79.5), now: t0.addingTimeInterval(20)).isEmpty)
    let thermalAlerts = engine.evaluate(snap(tempC: 80.2), now: t0.addingTimeInterval(35))
    #expect(thermalAlerts.map(\.id) == ["mysticks.thermal.wifi-1917"])
    // Cooldown prevents repeat within 15m
    #expect(engine.evaluate(snap(tempC: 81.0), now: t0.addingTimeInterval(60)).isEmpty)
    // Drop below 72 resets sustain window
    #expect(engine.evaluate(snap(tempC: 70.0), now: t0.addingTimeInterval(1000)).isEmpty)
    #expect(engine.evaluate(snap(tempC: 79.0), now: t0.addingTimeInterval(1010)).isEmpty)
    #expect(engine.evaluate(snap(tempC: 79.0), now: t0.addingTimeInterval(1045)).map(\.id) == ["mysticks.thermal.wifi-1917"])

    // Quota jump straight to 92% fires 90% once without also firing 75%
    let q90 = engine.evaluate(snap(usedGB: 18.4, limitGB: 20), now: t0.addingTimeInterval(1100))
    #expect(q90.map(\.id) == ["mysticks.quota.wifi-1917.90"])
    #expect(engine.evaluate(snap(usedGB: 18.6, limitGB: 20), now: t0.addingTimeInterval(1110)).isEmpty)
    let q100 = engine.evaluate(snap(usedGB: 20.1, limitGB: 20), now: t0.addingTimeInterval(1120))
    #expect(q100.map(\.id) == ["mysticks.quota.wifi-1917.100"])

    // Burst drain >= 150 MiB in < 3m
    #expect(engine.evaluate(snap(bytes: 50_000_000), now: t0.addingTimeInterval(2000)).isEmpty)
    let burst = engine.evaluate(snap(bytes: 50_000_000 + 160 * 1_048_576), now: t0.addingTimeInterval(2090))
    #expect(burst.map(\.id) == ["mysticks.burst.wifi-1917"])
    // 30m cooldown suppresses immediate re-fire
    #expect(engine.evaluate(snap(bytes: 50_000_000 + 350 * 1_048_576), now: t0.addingTimeInterval(2150)).isEmpty)
}

@Test func smartAlertsFull4GRoamingWeakSignalAndHomeWG() {
    let engine = SmartAlertEngine()
    let t0 = Date(timeIntervalSince1970: 1_765_756_800)

    func snap(
        full4G: Bool = false,
        wifi: Bool = true,
        roaming: Bool = false,
        rsrp: Int = -95,
        wgDown: Bool = false
    ) -> SmartAlertEngine.Snapshot {
        SmartAlertEngine.Snapshot(
            stickID: "wifi-1917",
            label: "wifi-1917",
            simKey: "sim-2",
            temperatureC: 48,
            monthlyUsedGB: 1,
            monthlyLimitGB: 20,
            totalCellularBytes: 1_000_000,
            dataEnabled: true,
            isRoaming: roaming,
            rsrp: rsrp,
            freshRF: true,
            homeRoutingMode: full4G ? .full4GAndHome : .splitHomeOnly,
            macWiFiOnline: wifi,
            wgConfigured: true,
            wgActive: true,
            homeReachable: wgDown ? false : true
        )
    }

    // Forgotten full-4G while Wi-Fi online (>= 15m)
    #expect(engine.evaluate(snap(full4G: true, wifi: true), now: t0).isEmpty)
    #expect(engine.evaluate(snap(full4G: true, wifi: true), now: t0.addingTimeInterval(14 * 60)).isEmpty)
    #expect(engine.evaluate(snap(full4G: true, wifi: true), now: t0.addingTimeInterval(15 * 60 + 5)).map(\.id) == ["mysticks.full4g.wifi-1917"])

    // Roaming fires once per roaming session
    #expect(engine.evaluate(snap(roaming: true), now: t0.addingTimeInterval(2000)).map(\.id) == ["mysticks.roaming.wifi-1917"])
    #expect(engine.evaluate(snap(roaming: true), now: t0.addingTimeInterval(2010)).isEmpty)
    #expect(engine.evaluate(snap(roaming: false), now: t0.addingTimeInterval(2020)).isEmpty)
    #expect(engine.evaluate(snap(roaming: true), now: t0.addingTimeInterval(2030)).map(\.id) == ["mysticks.roaming.wifi-1917"])

    // Weak signal <= -118 dBm for >= 2m
    #expect(engine.evaluate(snap(rsrp: -120), now: t0.addingTimeInterval(3000)).isEmpty)
    #expect(engine.evaluate(snap(rsrp: -119), now: t0.addingTimeInterval(3125)).map(\.id) == ["mysticks.signal.wifi-1917"])

    // Home WG tunnel outage >= 2m
    #expect(engine.evaluate(snap(wgDown: true), now: t0.addingTimeInterval(4000)).isEmpty)
    #expect(engine.evaluate(snap(wgDown: true), now: t0.addingTimeInterval(4125)).map(\.id) == ["mysticks.homewg.wifi-1917"])
}

@Test func cellLocationReportDecodes() throws {
    let json = #"{"checked_at":1765756800,"plmn":"46001","tac":"12345","global_cell_id":"67890","earfcn":1650,"band":"LTE B3","serving_pci":128,"loc_engine_lock":"none","neighbors":[{"pci":128,"earfcn":1650,"rsrp":-92.4,"rsrq":-9.1,"rssi":-65.0,"scope":"serving"},{"pci":204,"earfcn":1650,"rsrp":-104.2,"rsrq":-12.3,"rssi":-74.5,"scope":"intra"}]}"#
    let report = try JSONDecoder().decode(CellLocationReport.self, from: Data(json.utf8))
    #expect(report.plmn == "46001")
    #expect(report.servingPCI == 128)
    #expect(report.neighbors.count == 2)
    L10n.$overrideLanguage.withValue(.zhHans) {
        #expect(report.neighbors[0].scopeLabel == "服务小区")
        #expect(report.neighbors[1].scopeLabel == "同频邻区")
    }
    L10n.$overrideLanguage.withValue(.en) {
        #expect(report.neighbors[0].scopeLabel == "Serving")
        #expect(report.neighbors[1].scopeLabel == "Intra-Freq")
    }
}

@Test func dropzoneAndSMSCommandModelsDecode() throws {
    let dropJSON = #"{"files":[{"name":"demo.pdf","size":1048576,"mod_time":1765756800}],"total_bytes":1048576,"free_bytes":5368709120}"#
    let drop = try JSONDecoder().decode(DropzoneListResponse.self, from: Data(dropJSON.utf8))
    #expect(drop.files.count == 1)
    #expect(drop.files[0].name == "demo.pdf")
    #expect(drop.totalBytes == 1_048_576)

    let cmdJSON = ##"{"enabled":true,"whitelist":["13800138000"],"prefix":"#"}"##
    let cmd = try JSONDecoder().decode(SMSCommandConfigModel.self, from: Data(cmdJSON.utf8))
    #expect(cmd.enabled)
    #expect(cmd.whitelist == ["13800138000"])
    #expect(cmd.prefix == "#")
}

@MainActor @Test func perStickSettingsPersistIndependently() {
    let idA = "test-persist-a-\(UUID().uuidString.prefix(6))"
    let idB = "test-persist-b-\(UUID().uuidString.prefix(6))"
    defer {
        for id in [idA, idB] {
            UserDefaults.standard.removeObject(forKey: "mysticks.autoFailover.\(id)")
            UserDefaults.standard.removeObject(forKey: "mysticks.autoBudgetMB.\(id)")
            UserDefaults.standard.removeObject(forKey: "mysticks.testDomain.\(id)")
            UserDefaults.standard.removeObject(forKey: "mysticks.positions.\(id)")
        }
    }

    let s1 = StickStore(startServices: false)
    s1.setAutoFailover(true, for: idA)
    s1.setAutoBudgetMB(1200, for: idA)
    s1.setTestDomain("nas.home.arpa", for: idA)
    s1.appendPositions([PositionResult(name: "窗边", cell: "B3 · PCI 338", sinr: [15.0], rsrq: [-9], rsrp: [-88])], for: idA)

    s1.setAutoFailover(false, for: idB)
    s1.setAutoBudgetMB(300, for: idB)

    // Recreate store to simulate app relaunch
    let s2 = StickStore(startServices: false)
    s2.loadPersistedStickPrefs(for: idA)
    s2.loadPersistedStickPrefs(for: idB)
    #expect(s2.autoFailoverEnabled(for: idA) == true)
    #expect(s2.autoBudgetMB(for: idA) == 1200)
    #expect(s2.testDomain(for: idA) == "nas.home.arpa")
    #expect(s2.positionsForStick(idA).count == 1)
    #expect(s2.positionsForStick(idA)[0].name == "窗边")

    #expect(s2.autoFailoverEnabled(for: idB) == false)
    #expect(s2.autoBudgetMB(for: idB) == 300)
    #expect(s2.positionsForStick(idB).isEmpty)
}

@MainActor @Test func englishLocalizationHasNoChineseInCoreModelsAndAlerts() {
    func hasCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    L10n.$overrideLanguage.withValue(.en) {
        for sec in SidebarSection.allCases {
            #expect(!hasCJK(sec.title), "SidebarSection \(sec) leaked CJK: \(sec.title)")
        }
        let tunAlert = RouteCoordinator.tunBlackholeAlert(stickLabel: "1917")
        #expect(!hasCJK(tunAlert.title), "tunBlackholeAlert title leaked CJK: \(tunAlert.title)")
        #expect(!hasCJK(tunAlert.body), "tunBlackholeAlert body leaked CJK: \(tunAlert.body)")
        #expect(tunAlert.body.contains("TUN"))
        #expect(!hasCJK(ClashAPIError.invalidLoopbackURL.localizedDescription))
        #expect(!hasCJK(ClashAPIError.unauthorized.localizedDescription))
        for proto in USBProtocolMode.allCases {
            #expect(!hasCJK(proto.displayName))
            #expect(!hasCJK(proto.subtitle))
            #expect(!hasCJK(proto.badge))
        }
        for wm in StickWorkMode.allCases {
            #expect(!hasCJK(wm.title))
            #expect(!hasCJK(wm.detail))
        }
        for wg in WireGuardEgressMode.allCases {
            #expect(!hasCJK(wg.shortLabel))
            #expect(!hasCJK(wg.detail))
        }
        for hr in HomeRoutingMode.allCases {
            #expect(!hasCJK(hr.title))
            #expect(!hasCJK(hr.detail))
        }
        for preset in TravelPreset.allCases {
            #expect(!hasCJK(preset.title))
            #expect(!hasCJK(preset.detail))
        }
        for diag in DiagnosticPreset.allCases {
            #expect(!hasCJK(diag.title))
        }
        for role in [WiFiRadioRole.hotspotAP, .clientSTA, .off] {
            #expect(!hasCJK(role.title))
        }
        let stick = StickStore.makePlaceholderStick(id: "t-en", nickname: "t-en")
        for item in MacChecks.items(for: stick) {
            #expect(!hasCJK(item.title), "MacChecks title leaked CJK: \(item.title)")
            #expect(!hasCJK(item.detail), "MacChecks detail leaked CJK: \(item.detail)")
        }
        let translated = L10n.translateDynamic("蜂窝直连恢复")
        #expect(!hasCJK(translated))
        #expect(translated == "Cellular connectivity restored")
    }
}

@Test func clashControllerURLRestrictsToLoopbackOnly() {
    #expect(ClashTUNCoordinator.normalizedLoopbackBaseURL("127.0.0.1:9097") == "http://127.0.0.1:9097")
    #expect(ClashTUNCoordinator.normalizedLoopbackBaseURL("http://localhost:9090/") == "http://localhost:9090")
    #expect(ClashTUNCoordinator.normalizedLoopbackBaseURL("http://192.168.1.1:9097") == nil)
    #expect(ClashTUNCoordinator.normalizedLoopbackBaseURL("https://example.com:9097") == nil)
    #expect(ClashTUNCoordinator.normalizedLoopbackBaseURL("   ") == nil)
}
