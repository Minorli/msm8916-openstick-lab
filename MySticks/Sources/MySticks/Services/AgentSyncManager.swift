import Foundation
import CryptoKit

struct AgentManifest: Codable, Hashable, Sendable {
    let agentVersion: String
    let protocolVersion: Int
    let arch: String
    let sha256: String
    let bundleSHA256: String?
    let capabilities: [String]
    let builtAt: String

    var effectiveBundleSHA: String {
        if let b = bundleSHA256, !b.isEmpty { return b }
        return sha256
    }

    enum CodingKeys: String, CodingKey {
        case agentVersion = "agent_version"
        case protocolVersion = "protocol_version"
        case arch
        case sha256
        case bundleSHA256 = "bundle_sha256"
        case capabilities
        case builtAt = "built_at"
    }
}

enum AgentSyncState: Hashable, Sendable {
    case unknown
    case notInstalled(bundledVersion: String)
    case updateAvailable(installedVersion: String, bundledVersion: String)
    case upToDate(version: String, shaPrefix: String)
    case deploying(stage: String)
    case failed(String)
    case newerOnDevice(String)
    case blocked(String)

    var badgeText: String {
        switch self {
        case .unknown: return L("检测中", "Checking")
        case .notInstalled(let v): return L("未安装服务 (v\(v))", "Not Installed (v\(v))")
        case .updateAvailable(let old, let cur): return old == cur ? L("v\(cur) 需要修复", "v\(cur) Repair Needed") : L("可更新 v\(old) → v\(cur)", "Update v\(old) → v\(cur)")
        case .upToDate(let v, _): return L("v\(v) 已最新", "v\(v) Up to Date")
        case .deploying(let stage): return stage
        case .failed: return L("更新未完成", "Update Failed")
        case .newerOnDevice(let v): return L("设备版本 v\(v) 更高", "Device Newer (v\(v))")
        case .blocked: return L("请检查应用包", "Check App Bundle")
        }
    }

    var detail: String? {
        switch self {
        case .failed(let reason), .blocked(let reason): return L10n.translateDynamic(reason)
        case .newerOnDevice: return L("为避免降级，已保留设备上的服务。请更新 Mac 应用。", "Kept newer agent on device to prevent downgrade. Please update MySticks.")
        default: return nil
        }
    }

    var showBanner: Bool {
        if case .deploying = self { return true }
        return needsAction || detail != nil
    }

    var needsAction: Bool {
        switch self {
        case .notInstalled, .updateAvailable, .failed: return true
        default: return false
        }
    }
}

struct BundledAgentPayload: Sendable {
    let manifest: AgentManifest
    let binaryURL: URL
    let manifestURL: URL
    let installerURL: URL

    static func checksum(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Pin the exact three files for this operation. A rebuild may replace the app
    /// bundle while this process still holds its launch-time manifest.
    func stage(in dir: URL, appVersion: String?) throws -> BundledAgentPayload {
        let raw = try Data(contentsOf: manifestURL)
        let current = try JSONDecoder().decode(AgentManifest.self, from: raw)
        guard current.agentVersion == manifest.agentVersion, current.sha256 == manifest.sha256,
              current.effectiveBundleSHA == manifest.effectiveBundleSHA,
              appVersion == nil || appVersion == current.agentVersion else {
            throw ADBError.commandFailed("应用文件已更新，请退出并重新打开 MySticks。尚未向棒子写入文件。")
        }
        guard current.protocolVersion == 1, current.arch == "linux/arm64",
              AgentManifest.validVersion(current.agentVersion) else {
            throw ADBError.commandFailed("内置服务版本、架构或协议不兼容")
        }
        let binary = try Data(contentsOf: binaryURL)
        let script = try Data(contentsOf: installerURL)
        guard Self.checksum(binary) == current.sha256,
              Self.checksum(binary + script) == current.bundleSHA256 else {
            throw ADBError.commandFailed("应用内的服务程序或安装脚本与清单不一致，请重新打开完整的 MySticks.app。")
        }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let copy = BundledAgentPayload(manifest: current, binaryURL: dir.appendingPathComponent("stickd.new"),
            manifestURL: dir.appendingPathComponent("manifest.json.new"), installerURL: dir.appendingPathComponent("install-update.sh"))
        try binary.write(to: copy.binaryURL, options: .atomic)
        try raw.write(to: copy.manifestURL, options: .atomic)
        try script.write(to: copy.installerURL, options: .atomic)
        return copy
    }
}

extension AgentManifest {
    static func validVersion(_ value: String) -> Bool {
        value.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
    }

    func state(device: AgentManifest?, active: Bool, disk: String, running: String, version: String) -> AgentSyncState {
        for v in [device?.agentVersion, version].compactMap({ $0 }) where !v.isEmpty {
            guard Self.validVersion(v) else { return .blocked("设备版本格式异常，已暂停自动更新") }
            if agentVersion.compare(v, options: .numeric) == .orderedAscending {
                return .newerOnDevice(v)
            }
        }
        guard let device else { return .notInstalled(bundledVersion: agentVersion) }
        if active && device.agentVersion == agentVersion && version == agentVersion &&
            device.effectiveBundleSHA == effectiveBundleSHA && device.sha256 == sha256 &&
            disk == sha256 && running == sha256 && device.protocolVersion == protocolVersion && device.arch == arch {
            return .upToDate(version: agentVersion, shaPrefix: String(sha256.prefix(10)))
        }
        return .updateAvailable(installedVersion: device.agentVersion, bundledVersion: agentVersion)
    }
}

enum AgentPayloadLocator {
    static func locate() -> BundledAgentPayload? {
        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("agent", isDirectory: true))
        }
        // Never fall back to the working directory for a packaged app.
        if Bundle.main.bundleURL.pathExtension != "app" {
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            candidates.append(cwd.appendingPathComponent("Resources/agent", isDirectory: true))
            candidates.append(cwd.appendingPathComponent("MySticks/Resources/agent", isDirectory: true))
        }

        for dir in candidates {
            let manifestURL = dir.appendingPathComponent("manifest.json")
            let binaryURL = dir.appendingPathComponent("stickd-linux-arm64")
            let installerURL = dir.appendingPathComponent("install-update.sh")
            guard FileManager.default.fileExists(atPath: manifestURL.path),
                  FileManager.default.fileExists(atPath: binaryURL.path),
                  FileManager.default.fileExists(atPath: installerURL.path),
                  let data = try? Data(contentsOf: manifestURL),
                  let manifest = try? JSONDecoder().decode(AgentManifest.self, from: data) else {
                continue
            }
            return BundledAgentPayload(
                manifest: manifest,
                binaryURL: binaryURL,
                manifestURL: manifestURL,
                installerURL: installerURL
            )
        }
        return nil
    }
}
