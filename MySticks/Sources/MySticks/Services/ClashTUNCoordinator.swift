import AppKit
import Foundation
import Security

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
    private static let keychainService = "com.opensticklab.MySticks"
    private static let keychainAccount = "clash-controller-secret"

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

    // MARK: - Local Keychain Secret Storage

    static func loadSecret() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let str = String(data: data, encoding: .utf8) {
            return str
        }
        return ""
    }

    @discardableResult
    static func saveSecret(_ secret: String) -> Bool {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(baseQuery as CFDictionary)
        guard !secret.isEmpty, let data = secret.data(using: .utf8) else { return true }
        var add = baseQuery
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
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
}
