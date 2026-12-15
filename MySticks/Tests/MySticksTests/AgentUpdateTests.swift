import Foundation
import Testing
@testable import MySticks

private struct UpdateFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func write(version: String, contents: String) throws -> BundledAgentPayload {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let binary = Data(contents.utf8)
        let script = Data("installer".utf8)
        let m = AgentManifest(agentVersion: version, protocolVersion: 1, arch: "linux/arm64",
                              sha256: BundledAgentPayload.checksum(binary),
                              bundleSHA256: BundledAgentPayload.checksum(binary + script), capabilities: [], builtAt: "")
        let p = BundledAgentPayload(manifest: m, binaryURL: root.appendingPathComponent("binary"),
                                    manifestURL: root.appendingPathComponent("manifest"),
                                    installerURL: root.appendingPathComponent("installer"))
        try binary.write(to: p.binaryURL)
        try JSONEncoder().encode(m).write(to: p.manifestURL)
        try script.write(to: p.installerURL)
        return p
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func preventUpdateFromStaleRunningApp() throws {
    let f = UpdateFixture()
    defer { f.remove() }
    let old = try f.write(version: "0.5.0", contents: "old service")
    let new = try f.write(version: "0.8.0", contents: "new service")
    let tmp = f.root.appendingPathComponent("stage")
    #expect(throws: (any Error).self) { try old.stage(in: tmp, appVersion: "0.5.0") }
    #expect(throws: (any Error).self) { try new.stage(in: tmp, appVersion: "0.5.0") }
    #expect(!FileManager.default.fileExists(atPath: tmp.path))
}

@Test func pinAgentFilesDuringUpload() throws {
    let f = UpdateFixture()
    defer { f.remove() }
    let payload = try f.write(version: "1.0.0", contents: "correct")
    let pinned = try payload.stage(in: f.root.appendingPathComponent("pinned"), appVersion: "1.0.0")
    try Data("corrupt".utf8).write(to: payload.binaryURL)
    let data = try Data(contentsOf: pinned.binaryURL)
    #expect(BundledAgentPayload.checksum(data) == pinned.manifest.sha256)
    #expect(throws: (any Error).self) { try payload.stage(in: f.root.appendingPathComponent("bad"), appVersion: nil) }
    try data.write(to: payload.binaryURL)
    try Data("wrong script".utf8).write(to: payload.installerURL)
    #expect(throws: (any Error).self) { try payload.stage(in: f.root.appendingPathComponent("bad"), appVersion: nil) }
}

@Test func protectNewerDeviceAndVerifyAllLayers() throws {
    let f = UpdateFixture()
    defer { f.remove() }
    let target = try f.write(version: "1.0.0", contents: "target").manifest
    let newer = try f.write(version: "1.10.0", contents: "newer").manifest
    let state = target.state(device: newer, active: true, disk: newer.sha256, running: newer.sha256, version: "1.10.0")
    #expect(state == .newerOnDevice("1.10.0"))
    #expect(!state.needsAction)
    #expect(target.state(device: target, active: true, disk: target.sha256, running: "old", version: "1.0.0").needsAction)
    #expect(target.state(device: target, active: true, disk: "old", running: target.sha256, version: "1.0.0").needsAction)
    #expect(target.state(device: target, active: false, disk: target.sha256, running: target.sha256, version: "1.0.0").needsAction)
    #expect(target.state(device: target, active: true, disk: target.sha256, running: target.sha256, version: "0.8.0").needsAction)
    let ok = target.state(device: target, active: true, disk: target.sha256, running: target.sha256, version: "1.0.0")
    #expect(ok == .upToDate(version: "1.0.0", shaPrefix: String(target.sha256.prefix(10))))
}
