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
