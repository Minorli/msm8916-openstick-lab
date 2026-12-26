import AppKit
import Foundation

/// Read-only detection snapshot of a local Clash Verge / Mihomo installation.
struct ClashEnvironmentStatus: Equatable, Sendable {
    var installed: Bool = false
    var running: Bool = false
    var appName: String = "Clash Verge"

    var detected: Bool { installed || running }
}

/// Subset of Mihomo / Clash `GET /configs` response needed for safe TUN coordination.
struct ClashTUNInfo: Equatable, Sendable {
    var tunEnabled: Bool
    var stack: String
    var mode: String
}

enum ClashAPIError: LocalizedError, Equatable {
    case invalidLoopbackURL
    case unauthorized
    case unreachable(String)
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidLoopbackURL:
            return L("控制器地址仅允许本机回环（127.0.0.1 或 localhost）", "Controller URL must be loopback (127.0.0.1 or localhost)")
        case .unauthorized:
            return L("鉴权失败（401），请核对 Clash 外部控制器的 Secret", "Unauthorized (401); check your Clash External Controller Secret")
        case .unreachable(let msg):
            return L("无法连接 Clash 外部控制器（请确认已在 Clash Verge 开启外部控制）：\(msg)",
                     "Cannot reach Clash External Controller (enable it in Clash Verge Settings): \(msg)")
        case .httpStatus(let code):
            return L("Clash API 返回 HTTP \(code)", "Clash API returned HTTP \(code)")
        }
    }
}

/// Optional, environment-aware helper that talks ONLY to Clash / Mihomo's documented local
/// External Controller HTTP API (loopback only, explicitly opted-in by the user) to cleanly
/// bounce TUN around `Full 4G -> Split` transitions, working around upstream mihomo macOS #3510.
enum ClashTUNCoordinator {
    static let defaultControllerURL = "http://127.0.0.1:9097"

    private static var secretFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("MySticks", isDirectory: true)
            .appendingPathComponent("clash-controller.secret", isDirectory: false)
    }

    /// Read-only probe for local Clash Verge / Mihomo presence so users without Clash never see clutter.
    static func detectEnvironment() -> ClashEnvironmentStatus {
        let fm = FileManager.default
        let appPaths = [
            "/Applications/Clash Verge.app",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications/Clash Verge.app"),
            "/Applications/Mihomo Party.app",
            "/Applications/ClashX Meta.app"
        ]
        var installed = false
        var appName = "Clash Verge"
        for p in appPaths where fm.fileExists(atPath: p) {
            installed = true
            appName = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            break
        }

        var running = false
        for app in NSWorkspace.shared.runningApplications {
            let name = (app.localizedName ?? "").lowercased()
            let bid = (app.bundleIdentifier ?? "").lowercased()
            if name.contains("clash") || name.contains("mihomo") || bid.contains("clash") || bid.contains("mihomo") {
                running = true
                if let loc = app.localizedName, !loc.isEmpty { appName = loc }
                break
            }
        }
        if !running,
           let res = try? ProcessRunner.run("/usr/bin/pgrep", ["-f", "mihomo"], timeout: 1.5),
           res.status == 0 {
            running = true
            if !installed { appName = "Mihomo" }
        }
        return ClashEnvironmentStatus(installed: installed, running: running, appName: appName)
    }

    /// Normalizes and strictly restricts controller URLs to loopback (`127.0.0.1` / `localhost`)
    /// so Clash secrets can never leave the local Mac.
    static func normalizedLoopbackBaseURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withScheme = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"))
            ? trimmed
            : "http://\(trimmed)"
        guard var comps = URLComponents(string: withScheme),
              comps.scheme == "http",
              let host = comps.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" else {
            return nil
        }
        comps.path = ""
        comps.query = nil
        comps.fragment = nil
        return comps.url?.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: - Local Owner-Only (0600) Secret Storage
    // Stored under ~/Library/Application Support/MySticks/ with 0600 permissions instead of macOS Keychain,
    // because ad-hoc signed DMG updates change CDHash and would otherwise trigger blocking Keychain prompts on every upgrade.

    static func loadSecret() -> String {
        guard let raw = try? String(contentsOf: secretFileURL, encoding: .utf8) else { return "" }
        return raw.trimmingCharacters(in: .newlines)
    }

    @discardableResult
    static func saveSecret(_ secret: String) -> Bool {
        let fm = FileManager.default
        let url = secretFileURL
        if secret.isEmpty {
            try? fm.removeItem(at: url)
            return true
        }
        let dir = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = Data(secret.utf8)
            try data.write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Clash / Mihomo External Controller REST API

    private static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 4.0
        cfg.connectionProxyDictionary = [:]
        return URLSession(configuration: cfg)
    }

    static func fetchTUNConfig(baseURL rawURL: String, secret: String) async -> Result<ClashTUNInfo, ClashAPIError> {
        guard let base = normalizedLoopbackBaseURL(rawURL),
              let url = URL(string: "\(base)/configs") else {
            return .failure(.invalidLoopbackURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { return .failure(.unauthorized) }
            guard (200...299).contains(code) else { return .failure(.httpStatus(code)) }
            let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let tun = (json["tun"] as? [String: Any]) ?? [:]
            let enabled = (tun["enable"] as? Bool) ?? false
            let stack = (tun["stack"] as? String) ?? ""
            let mode = (json["mode"] as? String) ?? ""
            return .success(ClashTUNInfo(tunEnabled: enabled, stack: stack, mode: mode))
        } catch {
            return .failure(.unreachable(error.localizedDescription))
        }
    }

    static func setTUNEnabled(_ enabled: Bool, baseURL rawURL: String, secret: String) async throws {
        guard let base = normalizedLoopbackBaseURL(rawURL),
              let url = URL(string: "\(base)/configs") else {
            throw ClashAPIError.invalidLoopbackURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "PATCH"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["tun": ["enable": enabled]])
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let (_, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { throw ClashAPIError.unauthorized }
            guard (200...299).contains(code) else { throw ClashAPIError.httpStatus(code) }
        } catch let err as ClashAPIError {
            throw err
        } catch {
            throw ClashAPIError.unreachable(error.localizedDescription)
        }
    }

    /// Suspends Clash TUN before leaving Full 4G -> Split only when TUN is currently enabled
    /// via the user-configured External Controller, returning `true` if TUN must be restored afterward.
    static func suspendTUNBeforeSplitIfEnabled(baseURL: String, secret: String) async -> Bool {
        guard case .success(let info) = await fetchTUNConfig(baseURL: baseURL, secret: secret),
              info.tunEnabled else {
            return false
        }
        do {
            try await setTUNEnabled(false, baseURL: baseURL, secret: secret)
            try? await Task.sleep(for: .milliseconds(600))
            return true
        } catch {
            return false
        }
    }

    /// Guaranteed best-effort restore of Clash TUN (with 1 retry) after Split transition or rollback.
    static func restoreTUNAfterSplit(baseURL: String, secret: String) async {
        do {
            try await setTUNEnabled(true, baseURL: baseURL, secret: secret)
        } catch {
            try? await Task.sleep(for: .milliseconds(800))
            try? await setTUNEnabled(true, baseURL: baseURL, secret: secret)
        }
        try? await Task.sleep(for: .milliseconds(1200))
    }

    // MARK: - Connections, Rules, and Proxy Delay Endpoints

    private static func authorizedRequest(url: URL, method: String = "GET", secret: String) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        if !secret.isEmpty {
            req.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    static func fetchConnections(baseURL rawURL: String, secret: String) async -> Result<[ClashConnection], ClashAPIError> {
        guard let base = normalizedLoopbackBaseURL(rawURL),
              let url = URL(string: "\(base)/connections") else {
            return .failure(.invalidLoopbackURL)
        }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let (data, resp) = try await session.data(for: authorizedRequest(url: url, secret: secret))
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { return .failure(.unauthorized) }
            guard (200...299).contains(code) else { return .failure(.httpStatus(code)) }
            return .success(ClashDiagnostics.parseConnectionsJSON(data))
        } catch {
            return .failure(.unreachable(error.localizedDescription))
        }
    }

    @discardableResult
    static func closeConnection(id: String, baseURL rawURL: String, secret: String) async -> Bool {
        guard let base = normalizedLoopbackBaseURL(rawURL),
              let url = URL(string: "\(base)/connections/\(ClashDiagnostics.encodePathSegment(id))") else {
            return false
        }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let (_, resp) = try await session.data(for: authorizedRequest(url: url, method: "DELETE", secret: secret))
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return (200...299).contains(code)
        } catch {
            return false
        }
    }

    /// Selectively closes stale public/external Clash connections after a route switch,
    /// preserving loopback, link-local, and configured home-subnet connections.
    @discardableResult
    static func flushPublicConnections(
        preserveSubnets: [String],
        preserveDomains: [String] = [],
        baseURL rawURL: String,
        secret: String
    ) async -> Int {
        guard case .success(let conns) = await fetchConnections(baseURL: rawURL, secret: secret) else {
            return 0
        }
        let ids = ClashDiagnostics.selectZombieConnectionIDs(conns, preserveSubnets: preserveSubnets, preserveDomains: preserveDomains)
        guard !ids.isEmpty else { return 0 }
        return await withTaskGroup(of: Bool.self) { group in
            for id in ids {
                group.addTask { await closeConnection(id: id, baseURL: rawURL, secret: secret) }
            }
            var closed = 0
            for await ok in group where ok { closed += 1 }
            return closed
        }
    }

    static func fetchRules(baseURL rawURL: String, secret: String) async -> Result<[ClashRule], ClashAPIError> {
        guard let base = normalizedLoopbackBaseURL(rawURL),
              let url = URL(string: "\(base)/rules") else {
            return .failure(.invalidLoopbackURL)
        }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let (data, resp) = try await session.data(for: authorizedRequest(url: url, secret: secret))
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { return .failure(.unauthorized) }
            guard (200...299).contains(code) else { return .failure(.httpStatus(code)) }
            return .success(ClashDiagnostics.parseRulesJSON(data))
        } catch {
            return .failure(.unreachable(error.localizedDescription))
        }
    }

    static func fetchActiveProxySelection(baseURL rawURL: String, secret: String, mode: String) async -> Result<ClashProxySelection?, ClashAPIError> {
        guard let base = normalizedLoopbackBaseURL(rawURL),
              let url = URL(string: "\(base)/proxies") else {
            return .failure(.invalidLoopbackURL)
        }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let (data, resp) = try await session.data(for: authorizedRequest(url: url, secret: secret))
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 || code == 403 { return .failure(.unauthorized) }
            guard (200...299).contains(code) else { return .failure(.httpStatus(code)) }
            let root = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            let proxies = (root["proxies"] as? [String: Any]) ?? [:]
            return .success(ClashDiagnostics.resolveActiveProxyNode(from: proxies, mode: mode))
        } catch {
            return .failure(.unreachable(error.localizedDescription))
        }
    }

    static func measureProxyDelayMs(
        nodeName: String,
        baseURL rawURL: String,
        secret: String,
        testURL: String = "https://www.gstatic.com/generate_204",
        timeoutMs: Int = 4000
    ) async -> Double? {
        guard let base = normalizedLoopbackBaseURL(rawURL) else { return nil }
        let encodedNode = ClashDiagnostics.encodePathSegment(nodeName)
        var comps = URLComponents(string: "\(base)/proxies/\(encodedNode)/delay")
        comps?.queryItems = [
            URLQueryItem(name: "url", value: testURL),
            URLQueryItem(name: "timeout", value: String(timeoutMs))
        ]
        guard let url = comps?.url else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = TimeInterval(timeoutMs) / 1000.0 + 1.5
        cfg.timeoutIntervalForResource = cfg.timeoutIntervalForRequest + 1.0
        cfg.connectionProxyDictionary = [:]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        do {
            let (data, resp) = try await session.data(for: authorizedRequest(url: url, secret: secret))
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let delay = json["delay"] as? NSNumber else {
                return nil
            }
            return delay.doubleValue
        } catch {
            return nil
        }
    }
}
