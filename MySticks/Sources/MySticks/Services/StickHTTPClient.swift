import Foundation
import CryptoKit

struct NetworkEvent: Codable, Hashable, Sendable {
    let at: Int64
    let message: String
}

struct NetworkPlan: Encodable, Sendable {
    var action = "start"
    var edit_token: String?
    var route = ""
    var work = ""
    var wg = ""
    var standalone = ""
    var gateway = ""
    var hotspot_gateway: String?
    var ssid = ""
    var password = ""
}

enum DeviceIdentity {
    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func board(_ id: String) -> String {
        let data = try? JSONEncoder().encode(["board", id])
        return digest(String(decoding: data ?? Data(), as: UTF8.self))
    }
}

struct StickHTTPStatus: Codable, Sendable {
    let deviceID: String?
    let sequence: UInt64?
    let dataAllowed: Bool?
    let airplane: Bool?
    let temperature: Double?
    let thermalZones: [String: Double]?
    let voltage: Double?
    let current: Double?
    let watchdogActive: Bool?
    let watchdogTimeoutSec: Int?
    let hwButtonReady: Bool?
    let bamDmuxNoPM: Bool?
    let usbHIDActive: Bool?
    let hidJigglerActive: Bool?
    let usbMassStorageActive: Bool?
    let usbMassStorageRO: Bool?
    let usbDriveSizeMB: Int?
    let usbDriveUsedMB: Int?
    let usbACMActive: Bool?
    let ttlFixValue: Int?
    let hotspotLimitMbps: Int?
    let blockedMACs: [String]?
    let nftAvailable: Bool?
    let smartHealEnabled: Bool?
    let smartHealCount: Int?
    let lastSmartHealAt: Int64?
    let lastSmartHealReason: String?
    let smsCommandsEnabled: Bool?
    let dropzoneFileCount: Int?
    let dropzoneUsedBytes: UInt64?
    let trafficSource: String?
    let trafficWarning: String?
    let simKey: String?
    let standalone: String?
    let wgHandshake: Int64?
    let homeReachable: Bool?
    let cellularReachable: Bool?
    let archiveRevision: UInt64?
    let archiveError: String?
    let events: [NetworkEvent]?
    let trialUntil: Int64?
    let wwanIPv6: String?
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
    let hotspotFingerprint: String?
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
    let imei: String?
    let ownNumber: String?
    let iccid: String?
    let imsi: String?
    let simOperatorName: String?
    let operatorName: String
    let operatorCode: String?
    let registrationState: String
    let dataEnabled: Bool?
    let dataRoaming: Bool?
    let accessTech: String
    let signalPercent: Int
    let rsrp: Double?
    let rsrq: Double?
    let sinr: Double?
    let rssi: Double?
    let activeBand: String?
    let earfcn: Int?
    let pci: String?
    let cellID: String?
    let tac: String?
    let supportedBands: [String]
    let currentBands: [String]?
    let allowedMode: String?
    let ledsMuted: Bool?
    let voiceEmergencyOnly: Bool
    let hasSoundCard: Bool
    let smsItems: [HTTPLiveSMSItem]
    let activeCalls: [HTTPLiveCallItem]?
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
    let wgEgressMode: String?
    let homeDNSServer: String
    let homeDNSSuffixes: [String]
    let monthlyRxBytes: UInt64
    let monthlyTxBytes: UInt64
    let todayRxBytes: UInt64?
    let todayTxBytes: UInt64?
    let sessionRxBytes: UInt64?
    let sessionTxBytes: UInt64?
    let dailyTraffic: [HTTPDailyTrafficEntry]?
    let smsArchiveCount: Int
    let webhookConfigured: Bool
    let lpacInstalled: Bool

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case sequence, standalone, events
        case dataAllowed = "data_allowed"
        case airplane = "airplane_mode"
        case temperature = "temperature_c"
        case thermalZones = "thermal_zones"
        case voltage = "voltage_v"
        case current = "current_a"
        case watchdogActive = "watchdog_active"
        case watchdogTimeoutSec = "watchdog_timeout_sec"
        case hwButtonReady = "hw_button_ready"
        case bamDmuxNoPM = "bam_dmux_nopm"
        case usbHIDActive = "usb_hid_active"
        case hidJigglerActive = "hid_jiggler_active"
        case usbMassStorageActive = "usb_mass_storage_active"
        case usbMassStorageRO = "usb_mass_storage_ro"
        case usbDriveSizeMB = "usb_drive_size_mb"
        case usbDriveUsedMB = "usb_drive_used_mb"
        case usbACMActive = "usb_acm_active"
        case ttlFixValue = "ttl_fix_value"
        case hotspotLimitMbps = "hotspot_limit_mbps"
        case blockedMACs = "blocked_macs"
        case nftAvailable = "nft_available"
        case smartHealEnabled = "smart_heal_enabled"
        case smartHealCount = "smart_heal_count"
        case lastSmartHealAt = "last_smart_heal_at"
        case lastSmartHealReason = "last_smart_heal_reason"
        case smsCommandsEnabled = "sms_commands_enabled"
        case dropzoneFileCount = "dropzone_file_count"
        case dropzoneUsedBytes = "dropzone_used_bytes"
        case trafficSource = "traffic_source"
        case trafficWarning = "traffic_warning"
        case simKey = "sim_key"
        case wgHandshake = "wg_handshake"
        case homeReachable = "home_reachable"
        case cellularReachable = "cellular_reachable"
        case archiveRevision = "archive_revision"
        case archiveError = "archive_error"
        case trialUntil = "trial_until"
        case wwanIPv6 = "wwan_ipv6"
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
        case hotspotFingerprint = "hotspot_fingerprint"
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
        case imei
        case ownNumber = "own_number"
        case iccid, imsi
        case simOperatorName = "sim_operator_name"
        case operatorName = "operator_name"
        case operatorCode = "operator_code"
        case registrationState = "registration_state"
        case dataEnabled = "data_enabled"
        case dataRoaming = "data_roaming"
        case accessTech = "access_tech"
        case signalPercent = "signal_percent"
        case rsrp, rsrq, sinr, rssi
        case activeBand = "active_band"
        case earfcn, pci
        case cellID = "cell_id"
        case tac
        case supportedBands = "supported_bands"
        case currentBands = "current_bands"
        case allowedMode = "allowed_mode"
        case ledsMuted = "leds_muted"
        case voiceEmergencyOnly = "voice_emergency_only"
        case hasSoundCard = "has_sound_card"
        case smsItems = "sms_items"
        case activeCalls = "active_calls"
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
        case wgEgressMode = "wg_egress_mode"
        case homeDNSServer = "home_dns_server"
        case homeDNSSuffixes = "home_dns_suffixes"
        case monthlyRxBytes = "monthly_rx_bytes"
        case monthlyTxBytes = "monthly_tx_bytes"
        case todayRxBytes = "today_rx_bytes"
        case todayTxBytes = "today_tx_bytes"
        case sessionRxBytes = "session_rx_bytes"
        case sessionTxBytes = "session_tx_bytes"
        case dailyTraffic = "daily_traffic"
        case smsArchiveCount = "sms_archive_count"
        case webhookConfigured = "webhook_configured"
        case lpacInstalled = "lpac_installed"
    }
}

struct HTTPConnectedClient: Codable, Sendable {
    let name: String
    let ipAddress: String
    let mac: String?
    let signalRSSI: Int
    let rxBytes: UInt64?
    let txBytes: UInt64?
    let blocked: Bool?

    enum CodingKeys: String, CodingKey {
        case name, mac, blocked
        case ipAddress = "ip_address"
        case signalRSSI = "signal_rssi"
        case rxBytes = "rx_bytes"
        case txBytes = "tx_bytes"
    }
}

struct HTTPLiveSMSItem: Codable, Sendable {
    let id: String
    let number: String
    let text: String
    let timestamp: String
    let state: String
}

struct HTTPArchivedSMS: Codable, Sendable {
    let key: String
    let id: String
    let number: String
    let text: String
    let timestamp: String
    let state: String
    let otp: String?
    let savedAt: String?
    let delivery: String?
    let sim: String?

    enum CodingKeys: String, CodingKey {
        case key, id, number, text, timestamp, state, otp, delivery, sim
        case savedAt = "saved_at"
    }
}

struct HTTPLiveCallItem: Codable, Sendable {
    let id: String
    let number: String
    let direction: String
    let state: String
    let stateReason: String
    let audioPort: String

    enum CodingKeys: String, CodingKey {
        case id, number, direction, state
        case stateReason = "state_reason"
        case audioPort = "audio_port"
    }
}

struct HTTPDailyTrafficEntry: Codable, Sendable {
    let date: String
    let rxBytes: UInt64
    let txBytes: UInt64

    enum CodingKeys: String, CodingKey {
        case date
        case rxBytes = "rx_bytes"
        case txBytes = "tx_bytes"
    }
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
    let webhookFilter: String?
    let webhookURL: String
    let webhookKind: String
    let autoCleanSIMSlots: Bool

    enum CodingKeys: String, CodingKey {
        case webhookFilter = "webhook_filter"
        case webhookURL = "webhook_url"
        case webhookKind = "webhook_kind"
        case autoCleanSIMSlots = "auto_clean_sim_slots"
    }
}

struct HTTPWireGuardInfo: Codable, Sendable {
    let installed: Bool
    let configured: Bool
    let active: Bool
    let egressMode: String?
    let configRedacted: String?

    enum CodingKeys: String, CodingKey {
        case installed, configured, active
        case egressMode = "egress_mode"
        case configRedacted = "config_redacted"
    }
}

struct HTTPSpeedTestResult: Codable, Sendable, Equatable {
    let region: String
    let target: String
    let latencyMs: Int
    let downloadMbps: Double
    let bytes: Int64
    let durationMs: Int64
    let egressMode: String
    let testedAt: String

    enum CodingKeys: String, CodingKey {
        case region, target, bytes
        case latencyMs = "latency_ms"
        case downloadMbps = "download_mbps"
        case durationMs = "duration_ms"
        case egressMode = "egress_mode"
        case testedAt = "tested_at"
    }
}

/// Fast per-stick HTTP transport to stickd (uses dedicated per-stick ADB forward 127.0.0.1:<port>, with verified USB NCM fallback).
actor StickHTTPClient {
    private let trialEditToken = UUID().uuidString
    private let session: URLSession
    private var devices: [String: String] = [:]
    private var baseURLs: [String: String] = [:]
    /// Device tokens read over ADB loopback. stickd 1.0.2+ requires one on the USB network.
    private var tokens: [String: String] = [:]

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.5
        cfg.timeoutIntervalForResource = 80.0
        cfg.connectionProxyDictionary = [:] // Never route local stick traffic through system proxy
        self.session = URLSession(configuration: cfg)
    }

    func forget(_ id: String) {
        devices[id] = nil
        baseURLs[id] = nil
        tokens[id] = nil
    }

    func setBaseURL(_ baseURL: String, for stickID: String) {
        baseURLs[stickID] = baseURL
    }

    private func baseURL(for stickID: String, fallbackPort: Int? = nil) -> String {
        if let cached = baseURLs[stickID] { return cached }
        let port = fallbackPort ?? DeviceRegistry().slot(for: stickID).map { 17917 + $0 } ?? 0
        return "http://127.0.0.1:\(port)"
    }

    func fetchStatus(for stickID: String, localPort: Int, boardID: String, usbIP: String? = nil, background: Bool = false) async throws -> (StickHTTPStatus, String) {
        var candidates = ["http://127.0.0.1:\(localPort)"]
        if let usbIP, !usbIP.isEmpty, usbIP != "—" {
            candidates.append("http://\(usbIP):17917")
        }
        let path = background ? "/api/v1/status?bg=1" : "/api/v1/status"
        var lastError: Error = URLError(.cannotConnectToHost)
        for base in candidates {
            do {
                let data = try await get(base + path, timeout: 2.5, for: stickID)
                let decoded = try JSONDecoder().decode(StickHTTPStatus.self, from: data)
                // Guard against cross-talk when multiple sticks are attached simultaneously.
                let paired = DeviceRegistry().records.first { $0.id == stickID }
                if decoded.label != (paired?.remoteLabel ?? stickID) || decoded.deviceID != DeviceIdentity.board(boardID) ||
                    (stickID.hasPrefix("usb-") && paired?.boardDigest != decoded.deviceID) {
                    continue
                }
                devices[stickID] = decoded.deviceID
                baseURLs[stickID] = base
                if tokens[stickID] == nil, base.contains("127.0.0.1") {
                    _ = try? await fetchWebPIN(for: stickID)
                }
                return (decoded, base)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    func syncSystemTime(unix: Int64, for stickID: String) async throws {
        _ = try await post("/api/v1/system/time", body: ["unix": unix], for: stickID)
    }

    func setFlashGuard(enabled: Bool, for stickID: String) async throws {
        _ = try await post("/api/v1/system/flash-guard", body: ["enabled": enabled], for: stickID)
    }

    func fetchWebPIN(for stickID: String) async throws -> String {
        let data = try await get(baseURL(for: stickID) + "/api/v1/auth/pin", timeout: 3.0, for: stickID)
        struct Resp: Decodable { let pin: String; let token: String? }
        let resp = try JSONDecoder().decode(Resp.self, from: data)
        if let token = resp.token, token.count >= 32 { tokens[stickID] = token }
        return resp.pin
    }

    func setWebPIN(_ pin: String, for stickID: String) async throws -> String {
        let data = try await post("/api/v1/auth/pin", body: ["pin": pin], for: stickID)
        struct Resp: Decodable { let pin: String }
        return try JSONDecoder().decode(Resp.self, from: data).pin
    }

    func applyHomeRoutes(subnets: [String], mode: String, dnsServer: String, suffixes: [String], for stickID: String) async throws {
        let payload: [String: Any] = [
            "subnets": subnets,
            "mode": mode,
            "home_dns_server": dnsServer,
            "home_dns_suffixes": suffixes
        ]
        _ = try await postJSON("/api/v1/routes/home", object: payload, for: stickID)
    }

    func fetchWireGuard(for stickID: String) async throws -> HTTPWireGuardInfo {
        let data = try await get(baseURL(for: stickID) + "/api/v1/vpn/wireguard", timeout: 3.0, for: stickID)
        return try JSONDecoder().decode(HTTPWireGuardInfo.self, from: data)
    }

    func saveWireGuard(config: String?, enabled: Bool?, for stickID: String) async throws {
        var payload: [String: Any] = [:]
        if let config { payload["config"] = config }
        if let enabled { payload["enabled"] = enabled }
        _ = try await postJSON("/api/v1/vpn/wireguard", object: payload, for: stickID)
    }

    func setWireGuardEgressMode(_ mode: String, homeSubnets: [String], homeDNS: String, for stickID: String) async throws -> HTTPWireGuardInfo {
        let payload: [String: Any] = [
            "egress_mode": mode,
            "home_subnets": homeSubnets,
            "home_dns_server": homeDNS
        ]
        let data = try await postJSON("/api/v1/vpn/wireguard", object: payload, for: stickID)
        return try JSONDecoder().decode(HTTPWireGuardInfo.self, from: data)
    }

    func fetchSMSArchive(for stickID: String) async throws -> [HTTPArchivedSMS] {
        let data = try await get(baseURL(for: stickID) + "/api/v1/sms/archive", timeout: 3.5, for: stickID)
        struct Resp: Decodable { let items: [HTTPArchivedSMS] }
        return try JSONDecoder().decode(Resp.self, from: data).items
    }

    func sendSMS(number: String, text: String, for stickID: String) async throws {
        _ = try await postJSON("/api/v1/sms/send", object: ["number": number, "text": text], for: stickID)
    }

    func deleteSMS(id: String, key: String, for stickID: String) async throws {
        _ = try await postJSON("/api/v1/sms/delete", object: ["id": id, "key": key], for: stickID)
    }

    func dialCall(number: String, for stickID: String) async throws -> String {
        let data = try await postJSON("/api/v1/voice/dial", object: ["number": number], for: stickID)
        struct Resp: Decodable { let id: String? }
        return (try? JSONDecoder().decode(Resp.self, from: data).id) ?? ""
    }

    func acceptCall(id: String, for stickID: String) async throws {
        _ = try await postJSON("/api/v1/voice/accept", object: ["id": id], for: stickID)
    }

    func hangupCall(id: String?, for stickID: String) async throws {
        var obj: [String: Any] = [:]
        if let id, !id.isEmpty { obj["id"] = id }
        _ = try await postJSON("/api/v1/voice/hangup", object: obj, for: stickID)
    }

    func sendDTMF(id: String, dtmf: String, for stickID: String) async throws {
        _ = try await postJSON("/api/v1/voice/dtmf", object: ["id": id, "dtmf": dtmf], for: stickID)
    }

    func clearTerminatedCalls(for stickID: String) async throws {
        _ = try await postJSON("/api/v1/voice/clear", object: [:], for: stickID)
    }

    func setWorkMode(_ mode: String, for stickID: String) async throws {
        _ = try await postJSON("/api/v1/work-mode", object: ["mode": mode], for: stickID)
    }

    func setCellularData(_ enabled: Bool, for stickID: String) async throws {
        _ = try await post("/api/v1/modem/data", body: ["enabled": enabled], for: stickID)
    }

    func setDataRoaming(_ enabled: Bool, for stickID: String) async throws {
        _ = try await post("/api/v1/modem/roaming", body: ["enabled": enabled], for: stickID)
    }

    func setAPN(_ apn: String, for stickID: String) async throws {
        _ = try await postJSON("/api/v1/modem/apn", object: ["apn": apn], for: stickID)
    }

    func runSpeedTest(region: String, for stickID: String) async throws -> HTTPSpeedTestResult {
        let payload = try JSONSerialization.data(withJSONObject: ["region": region])
        let data = try await postRaw("/api/v1/network/speedtest", data: payload, for: stickID, timeout: 16.0)
        return try JSONDecoder().decode(HTTPSpeedTestResult.self, from: data)
    }

    /// Replaces the stick's device token and keeps the new one for this Mac.
    func rotateDeviceToken(for stickID: String) async throws {
        let data = try await postJSON("/api/v1/auth/token", object: [:], for: stickID)
        struct Resp: Decodable { let token: String }
        let token = try JSONDecoder().decode(Resp.self, from: data).token
        guard token.count >= 32 else { throw ADBError.commandFailed("设备返回的令牌无效") }
        tokens[stickID] = token
    }

    func fetchPreflight(for stickID: String) async throws -> PreflightReport {
        let data = try await get(baseURL(for: stickID) + "/api/v1/preflight", timeout: 10.0, for: stickID)
        return try JSONDecoder().decode(PreflightReport.self, from: data)
    }

    func fetchSystemLogs(for stickID: String) async throws -> String {
        let data = try await get(baseURL(for: stickID) + "/api/v1/logs", timeout: 6.0, for: stickID)
        struct Resp: Decodable { let output: String }
        return try JSONDecoder().decode(Resp.self, from: data).output
    }

    func setRadioPolicy(allowedMode: String, bands: [String], for stickID: String) async throws {
        var obj: [String: Any] = [:]
        if !allowedMode.isEmpty { obj["allowed_mode"] = allowedMode }
        if !bands.isEmpty { obj["bands"] = bands }
        _ = try await postJSON("/api/v1/modem/radio", object: obj, for: stickID)
    }

    func setLEDsMuted(_ muted: Bool, for stickID: String) async throws {
        _ = try await post("/api/v1/system/leds", body: ["muted": muted], for: stickID)
    }

    func softResetModem(for stickID: String) async throws {
        _ = try await postJSON("/api/v1/modem/reset", object: [:], for: stickID)
    }

    func rebootStick(for stickID: String) async throws {
        _ = try await postJSON("/api/v1/system/reboot", object: [:], for: stickID)
    }

    func resetMonthlyTraffic(for stickID: String) async throws {
        _ = try await postJSON("/api/v1/traffic/reset", object: [:], for: stickID)
    }

    func fetchWebhookConfig(for stickID: String) async throws -> HTTPWebhookConfig {
        let data = try await get(baseURL(for: stickID) + "/api/v1/sms/webhook", timeout: 3.0, for: stickID)
        return try JSONDecoder().decode(HTTPWebhookConfig.self, from: data)
    }

    func saveWebhookConfig(url: String, kind: String, filter: String, autoClean: Bool, for stickID: String) async throws {
        _ = try await postJSON("/api/v1/sms/webhook", object: [
            "webhook_filter": filter, "webhook_url": url,
            "webhook_kind": kind,
            "auto_clean_sim_slots": autoClean
        ], for: stickID)
    }

    func setSOCKS5(enabled: Bool, for stickID: String) async throws {
        _ = try await post("/api/v1/socks5", body: ["enabled": enabled], for: stickID)
    }

    func fetchEUICCInfo(for stickID: String) async throws -> HTTPEUICCInfo {
        let data = try await get(baseURL(for: stickID) + "/api/v1/euicc/info", timeout: 5.0, for: stickID)
        return try JSONDecoder().decode(HTTPEUICCInfo.self, from: data)
    }

    func downloadEUICC(activationCode: String, confirmationCode: String, for stickID: String) async throws -> String {
        let data = try await post("/api/v1/euicc/download", body: ["activation_code": activationCode, "confirmation_code": confirmationCode], for: stickID)
        return String(data: data, encoding: .utf8) ?? "ok"
    }

    func tryMode(_ plan: NetworkPlan, adjusting: Bool, for id: String) async throws {
        var edit = plan
        edit.edit_token = trialEditToken
        edit.action = adjusting ? "adjust" : "start"
        try await trial(edit, for: id)
    }

    func trial(_ plan: NetworkPlan, for id: String) async throws {
        _ = try await postRaw("/api/v1/network/trial", data: JSONEncoder().encode(plan), for: id, timeout: 70)
    }

    func setAirplane(_ on: Bool, for id: String) async throws {
        _ = try await post("/api/v1/modem/airplane", body: ["enabled": on], for: id)
    }

    func switchUSB(_ mode: USBProtocolMode, for id: String) async throws {
        _ = try await post("/api/v1/usb/protocol", body: ["protocol": mode.rawValue], for: id)
    }

    func switchSIM(_ slot: Int, for id: String) async throws {
        _ = try await post("/api/v1/sim/switch", body: ["slot": slot], for: id)
    }

    func hotspot(_ enabled: Bool, for id: String) async throws {
        _ = try await post("/api/v1/wifi/hotspot", body: ["enabled": enabled], for: id)
    }

    func hotspot(ssid: String, password: String, channel: Int, for id: String) async throws {
        _ = try await postJSON("/api/v1/wifi/hotspot", object: ["ssid":ssid,"password":password,"channel":channel], for:id)
    }

    func scan(for id: String) async throws -> [ScannedWiFiNetwork] {
        struct Scan: Decodable { var networks: [ScannedWiFiNetwork] }
        let data = try await postRaw("/api/v1/wifi/scan", data: Data("{}".utf8), for: id, timeout: 35)
        return try JSONDecoder().decode(Scan.self, from: data).networks
    }

    // MARK: - Hardware Lab (MacOnly)

    func fetchCellLocation(for id: String) async throws -> CellLocationReport {
        let data = try await get("\(baseURL(for: id))/api/v1/lab/cell-location", timeout: 12, for: id)
        return try JSONDecoder().decode(CellLocationReport.self, from: data)
    }

    func setLabUSBGadget(hid: Bool, massStorage: Bool, readOnly: Bool, sizeMB: Int, acm: Bool, for id: String) async throws {
        _ = try await postJSON("/api/v1/lab/usb-gadget", object: [
            "hid": hid,
            "mass_storage": massStorage,
            "mass_storage_ro": readOnly,
            "mass_storage_size_mb": sizeMB,
            "acm": acm,
        ], for: id)
    }

    func rebuildUSBDrive(sizeMB: Int, for id: String) async throws {
        _ = try await postJSON("/api/v1/lab/usb-drive/rebuild", object: ["size_mb": sizeMB], for: id)
    }

    func jiggleHID(for id: String) async throws {
        _ = try await postRaw("/api/v1/lab/hid/jiggle", data: Data("{}".utf8), for: id)
    }

    func setHIDJiggler(enabled: Bool, for id: String) async throws {
        _ = try await post("/api/v1/lab/hid/jiggler", body: ["enabled": enabled], for: id)
    }

    func typeHIDText(_ text: String, pressEnter: Bool, for id: String) async throws {
        _ = try await postJSON("/api/v1/lab/hid/type", object: ["text": text, "press_enter": pressEnter], for: id)
    }

    func setLabTTL(_ ttl: Int, for id: String) async throws {
        _ = try await postJSON("/api/v1/lab/ttl", object: ["ttl": ttl], for: id)
    }

    func setHotspotGuard(limitMbps: Int? = nil, blockMAC: String? = nil, unblockMAC: String? = nil, for id: String) async throws {
        var obj: [String: Any] = [:]
        if let limitMbps { obj["limit_mbps"] = limitMbps }
        if let blockMAC { obj["block_mac"] = blockMAC }
        if let unblockMAC { obj["unblock_mac"] = unblockMAC }
        _ = try await postJSON("/api/v1/lab/hotspot-guard", object: obj, for: id)
    }

    func setSmartHeal(enabled: Bool, for id: String) async throws {
        _ = try await post("/api/v1/lab/smart-heal", body: ["enabled": enabled], for: id)
    }

    func fetchSMSCommands(for id: String) async throws -> SMSCommandConfigModel {
        let data = try await get("\(baseURL(for: id))/api/v1/lab/sms-commands", timeout: 8, for: id)
        return try JSONDecoder().decode(SMSCommandConfigModel.self, from: data)
    }

    func saveSMSCommands(_ cfg: SMSCommandConfigModel, for id: String) async throws -> SMSCommandConfigModel {
        let data = try await post("/api/v1/lab/sms-commands", body: cfg, for: id)
        return try JSONDecoder().decode(SMSCommandConfigModel.self, from: data)
    }

    // MARK: - Zero-Cellular LAN Dropzone

    func fetchDropzoneFiles(for id: String) async throws -> DropzoneListResponse {
        let data = try await get("\(baseURL(for: id))/api/v1/files", timeout: 8, for: id)
        return try JSONDecoder().decode(DropzoneListResponse.self, from: data)
    }

    func uploadDropzoneFile(fileURL: URL, for id: String) async throws {
        let name = fileURL.lastPathComponent
        guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "\(baseURL(for: id))/api/v1/files/upload?name=\(encoded)") else {
            throw URLError(.badURL)
        }
        guard let device = devices[id], !device.isEmpty else {
            throw ADBError.commandFailed("请等待设备身份核验完成")
        }
        var req = URLRequest(url: url, timeoutInterval: 600)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        req.setValue(device, forHTTPHeaderField: "X-MySticks-Device")
        if let token = tokens[id] { req.setValue(token, forHTTPHeaderField: "X-MySticks-Token") }
        let (data, resp) = try await session.upload(for: req, fromFile: fileURL)
        try validate(resp: resp, data: data)
    }

    func downloadDropzoneFile(name: String, to destinationURL: URL, for id: String) async throws {
        guard let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "\(baseURL(for: id))/api/v1/files/download?name=\(encoded)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 600)
        req.httpMethod = "GET"
        if let token = tokens[id] { req.setValue(token, forHTTPHeaderField: "X-MySticks-Token") }
        let (tmpURL, resp) = try await session.download(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ADBError.commandFailed("下载失败（HTTP \(http.statusCode)）")
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: tmpURL, to: destinationURL)
    }

    func deleteDropzoneFile(name: String, for id: String) async throws {
        _ = try await postJSON("/api/v1/files/delete", object: ["name": name], for: id)
    }

    // MARK: - Helpers

    private func get(_ urlString: String, timeout: TimeInterval, for stickID: String? = nil) async throws -> Data {
        guard let url = URL(string: urlString) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        if let stickID, let token = tokens[stickID] { req.setValue(token, forHTTPHeaderField: "X-MySticks-Token") }
        let (data, resp) = try await session.data(for: req)
        try validate(resp: resp, data: data)
        return data
    }

    private func post<T: Encodable>(_ path: String, body: T, for stickID: String) async throws -> Data {
        let payload = try JSONEncoder().encode(body)
        return try await postRaw(path, data: payload, for: stickID)
    }

    private func postJSON(_ path: String, object: [String: Any], for stickID: String) async throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: object)
        return try await postRaw(path, data: payload, for: stickID)
    }

    private func postRaw(_ path: String, data payload: Data, for stickID: String, timeout: TimeInterval = 32.0) async throws -> Data {
        guard let url = URL(string: baseURL(for: stickID) + path) else { throw URLError(.badURL) }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        guard let device = devices[stickID], !device.isEmpty else {
            throw ADBError.commandFailed("请等待设备身份核验完成")
        }
        req.setValue(device, forHTTPHeaderField: "X-MySticks-Device")
        if let token = tokens[stickID] { req.setValue(token, forHTTPHeaderField: "X-MySticks-Token") }
        req.setValue(UUID().uuidString, forHTTPHeaderField: "Idempotency-Key")
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = payload
        do {
            let (data, resp) = try await session.data(for: req)
            try validate(resp: resp, data: data)
            return data
        } catch is URLError {
            throw ADBError.commandFailed("结果待确认，请先刷新设备记录，勿重复提交")
        }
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
