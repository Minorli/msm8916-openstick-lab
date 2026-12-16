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
    #expect(report.verdict == "1 项需处理")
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
    #expect(MacChecks.verdict(MacChecks.items(for: stick)) == (true, "可出发"))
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
