import Foundation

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

    var badgeText: String {
        switch self {
        case .unknown: return "检测中"
        case .notInstalled(let v): return "未安装服务 (v\(v))"
        case .updateAvailable(let old, let cur): return "可更新 v\(old) → v\(cur)"
        case .upToDate(let v, _): return "v\(v) 已最新"
        case .deploying(let stage): return stage
        case .failed: return "更新失败"
        }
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
}

enum AgentPayloadLocator {
    static func locate() -> BundledAgentPayload? {
        var candidates: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("agent", isDirectory: true))
        }
        // Fallback for `swift run` during development
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("Resources/agent", isDirectory: true))
        candidates.append(cwd.appendingPathComponent("MySticks/Resources/agent", isDirectory: true))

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
