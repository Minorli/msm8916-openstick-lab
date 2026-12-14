import Foundation

struct StickHTTPStatus: Codable, Sendable {
    let agentVersion: String
    let agentSHA256: String
    let capabilities: [String]
    let hostname: String
    let label: String
    let kernel: String
    let osName: String
    let uptimeSeconds: Int
    let cpuMHz: Int
    let memTotalMB: Int
    let memUsedMB: Int
    let diskSummary: String
    let activeUSBFunctions: [String]
    let detectedUSBProtocol: String
    let udcState: String
    let powerSource: String
    let usbIP: String
    let wifiIP: String
    let wwanIP: String
    let rxBytesTotal: UInt64
    let txBytesTotal: UInt64
    let wifiEnabled: Bool
    let wifiRole: String
    let connectedSTASSID: String
    let wifiSSID: String
    let wifiChannel: Int
    let wifiClients: [HTTPConnectedClient]
    let apn: String
    let activeSIMSlot: Int
    let supportsSIMSwitch: Bool
    let homeSubnets: [String]
    let homeRoutingMode: String
    let vpnStatusSummary: String
    let modemState: String
    let modemFailedReason: String
    let modemRevision: String
    let operatorName: String
    let registrationState: String
    let accessTech: String
    let signalPercent: Int
    let supportedBands: [String]
    let voiceEmergencyOnly: Bool
    let hasSoundCard: Bool
    let smsItems: [HTTPLiveSMSItem]
    let socks5Running: Bool
    let socks5Port: Int
    let systemTimeUnix: Int64
    let flashGuardEnabled: Bool
    let mssClampingActive: Bool
    let webPINConfigured: Bool
    let sshWeakPasswordWarn: Bool
    let wgInstalled: Bool
    let wgConfigured: Bool
    let wgActive: Bool
    let homeDNSServer: String
    let homeDNSSuffixes: [String]
    let monthlyRxBytes: UInt64
    let monthlyTxBytes: UInt64
    let smsArchiveCount: Int
    let webhookConfigured: Bool
    let lpacInstalled: Bool

    enum CodingKeys: String, CodingKey {
        case agentVersion = "agent_version"
        case agentSHA256 = "agent_sha256"
        case capabilities, hostname, label, kernel
        case osName = "os_name"
        case uptimeSeconds = "uptime_seconds"
        case cpuMHz = "cpu_mhz"
        case memTotalMB = "mem_total_mb"
        case memUsedMB = "mem_used_mb"
        case diskSummary = "disk_summary"
        case activeUSBFunctions = "active_usb_functions"
        case detectedUSBProtocol = "detected_usb_protocol"
        case udcState = "udc_state"
        case powerSource = "power_source"
        case usbIP = "usb_ip"
        case wifiIP = "wifi_ip"
        case wwanIP = "wwan_ip"
        case rxBytesTotal = "rx_bytes_total"
        case txBytesTotal = "tx_bytes_total"
        case wifiEnabled = "wifi_enabled"
        case wifiRole = "wifi_role"
        case connectedSTASSID = "connected_sta_ssid"
        case wifiSSID = "wifi_ssid"
        case wifiChannel = "wifi_channel"
        case wifiClients = "wifi_clients"
        case apn
        case activeSIMSlot = "active_sim_slot"
        case supportsSIMSwitch = "supports_sim_switch"
        case homeSubnets = "home_subnets"
        case homeRoutingMode = "home_routing_mode"
        case vpnStatusSummary = "vpn_status_summary"
        case modemState = "modem_state"
        case modemFailedReason = "modem_failed_reason"
        case modemRevision = "modem_revision"
        case operatorName = "operator_name"
        case registrationState = "registration_state"
        case accessTech = "access_tech"
        case signalPercent = "signal_percent"
        case supportedBands = "supported_bands"
        case voiceEmergencyOnly = "voice_emergency_only"
        case hasSoundCard = "has_sound_card"
        case smsItems = "sms_items"
        case socks5Running = "socks5_running"
        case socks5Port = "socks5_port"
        case systemTimeUnix = "system_time_unix"
        case flashGuardEnabled = "flash_guard_enabled"
        case mssClampingActive = "mss_clamping_active"
        case webPINConfigured = "web_pin_configured"
        case sshWeakPasswordWarn = "ssh_weak_password_warning"
        case wgInstalled = "wg_installed"
        case wgConfigured = "wg_configured"
        case wgActive = "wg_active"
        case homeDNSServer = "home_dns_server"
        case homeDNSSuffixes = "home_dns_suffixes"
        case monthlyRxBytes = "monthly_rx_bytes"
        case monthlyTxBytes = "monthly_tx_bytes"
        case smsArchiveCount = "sms_archive_count"
        case webhookConfigured = "webhook_configured"
        case lpacInstalled = "lpac_installed"
    }
}

struct HTTPConnectedClient: Codable, Sendable {
    let name: String
    let ipAddress: String
    let signalRSSI: Int

    enum CodingKeys: String, CodingKey {
        case name
        case ipAddress = "ip_address"
        case signalRSSI = "signal_rssi"
    }
}

struct HTTPLiveSMSItem: Codable, Sendable {
    let id: String
    let number: String
    let text: String
    let timestamp: String
    let state: String
}

struct HTTPEUICCInfo: Codable, Sendable {
    let lpacInstalled: Bool
    let qmiReady: Bool
    let message: String

    enum CodingKeys: String, CodingKey {
        case lpacInstalled = "lpac_installed"
        case qmiReady = "qmi_ready"
        case message
    }
}

struct HTTPWebhookConfig: Codable, Sendable {
    let webhookURL: String
    let webhookKind: String
    let autoCleanSIMSlots: Bool

    enum CodingKeys: String, CodingKey {
        case webhookURL = "webhook_url"
        case webhookKind = "webhook_kind"
        case autoCleanSIMSlots = "auto_clean_sim_slots"
    }
}

/// Fast HTTP-first transport to stickd (prefers USB NCM direct 192.168.68.1:17917, then ADB forward 127.0.0.1:17917).
actor StickHTTPClient {
    private let session: URLSession
    private var preferredBaseURL: String = "http://127.0.0.1:17917"

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        cfg.timeoutIntervalForResource = 12.0
        cfg.connectionProxyDictionary = [:] // Never route local stick traffic through system proxy
        self.session = URLSession(configuration: cfg)
    }

    func activeBaseURL() -> String { preferredBaseURL }

    func fetchStatus() async throws -> (StickHTTPStatus, String) {
        let candidates = ["http://192.168.68.1:17917", "http://127.0.0.1:17917"]
        var lastError: Error = URLError(.cannotConnectToHost)
        for base in candidates {
            do {
                let data = try await get(base + "/api/v1/status", timeout: 1.8)
                let decoded = try JSONDecoder().decode(StickHTTPStatus.self, from: data)
                preferredBaseURL = base
                return (decoded, base)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    func syncSystemTime(unix: Int64) async throws {
        _ = try await post("/api/v1/system/time", body: ["unix": unix])
    }

    func setFlashGuard(enabled: Bool) async throws {
        _ = try await post("/api/v1/system/flash-guard", body: ["enabled": enabled])
    }

    func fetchWebPIN() async throws -> String {
        let data = try await get(preferredBaseURL + "/api/v1/auth/pin", timeout: 3.0)
        struct Resp: Decodable { let pin: String }
        return try JSONDecoder().decode(Resp.self, from: data).pin
    }

    func setWebPIN(_ pin: String) async throws -> String {
        let data = try await post("/api/v1/auth/pin", body: ["pin": pin])
        struct Resp: Decodable { let pin: String }
        return try JSONDecoder().decode(Resp.self, from: data).pin
    }

    func applyHomeRoutes(subnets: [String], mode: String, dnsServer: String, suffixes: [String]) async throws {
        let payload: [String: Any] = [
            "subnets": subnets,
            "mode": mode,
            "home_dns_server": dnsServer,
            "home_dns_suffixes": suffixes
        ]
        _ = try await postJSON("/api/v1/routes/home", object: payload)
    }

    func saveWireGuard(config: String?, enabled: Bool?) async throws {
        var payload: [String: Any] = [:]
        if let config { payload["config"] = config }
        if let enabled { payload["enabled"] = enabled }
        _ = try await postJSON("/api/v1/vpn/wireguard", object: payload)
    }

    func fetchWebhookConfig() async throws -> HTTPWebhookConfig {
        let data = try await get(preferredBaseURL + "/api/v1/sms/webhook", timeout: 3.0)
        return try JSONDecoder().decode(HTTPWebhookConfig.self, from: data)
    }

    func saveWebhookConfig(url: String, kind: String, autoClean: Bool) async throws {
        _ = try await postJSON("/api/v1/sms/webhook", object: [
            "webhook_url": url,
            "webhook_kind": kind,
            "auto_clean_sim_slots": autoClean
        ])
    }

    func setSOCKS5(enabled: Bool) async throws {
        _ = try await post("/api/v1/socks5", body: ["enabled": enabled])
    }

    func fetchEUICCInfo() async throws -> HTTPEUICCInfo {
        let data = try await get(preferredBaseURL + "/api/v1/euicc/info", timeout: 5.0)
        return try JSONDecoder().decode(HTTPEUICCInfo.self, from: data)
    }

    func downloadEUICC(activationCode: String) async throws -> String {
        let data = try await post("/api/v1/euicc/download", body: ["activation_code": activationCode])
        return String(data: data, encoding: .utf8) ?? "ok"
    }

    // MARK: - Helpers

    private func get(_ urlString: String, timeout: TimeInterval) async throws -> Data {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        let (data, resp) = try await session.data(for: req)
        try validate(resp: resp, data: data)
        return data
    }

    private func post<T: Encodable>(_ path: String, body: T) async throws -> Data {
        let payload = try JSONEncoder().encode(body)
        return try await postRaw(path, data: payload)
    }

    private func postJSON(_ path: String, object: [String: Any]) async throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: object)
        return try await postRaw(path, data: payload)
    }

    private func postRaw(_ path: String, data payload: Data) async throws -> Data {
        guard let url = URL(string: preferredBaseURL + path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: 10.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload
        let (data, resp) = try await session.data(for: req)
        try validate(resp: resp, data: data)
        return data
    }

    private func validate(resp: URLResponse, data: Data) throws {
        guard let http = resp as? HTTPURLResponse else { return }
        guard (200...299).contains(http.statusCode) else {
            struct ErrResp: Decodable { let error: String? }
            let msg = (try? JSONDecoder().decode(ErrResp.self, from: data))?.error ?? "HTTP \(http.statusCode)"
            throw ADBError.commandFailed(msg)
        }
    }
}
