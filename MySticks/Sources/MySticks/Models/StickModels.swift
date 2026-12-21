import Foundation
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case overview = "概览"
    case comms = "通信"
    case network = "网络"
    case travel = "出行"
    case device = "设备"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return L("概览", "Overview")
        case .comms: return L("通信", "Comms")
        case .network: return L("网络", "Network")
        case .travel: return L("出行", "Travel")
        case .device: return L("设备", "Device")
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .comms: return "message.fill"
        case .network: return "network"
        case .travel: return "point.3.connected.trianglepath.dotted"
        case .device: return "cpu"
        }
    }
}

enum USBProtocolMode: String, CaseIterable, Identifiable {
    case cdcNCM = "CDC NCM"
    case cdcECM = "CDC ECM"
    case rndis = "RNDIS"
    case adbOnly = "仅 ADB 调试"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .adbOnly: return L("仅 ADB", "ADB Only")
        default: return rawValue
        }
    }

    var subtitle: String {
        switch self {
        case .cdcNCM: return L("macOS / Linux 原生免驱高速网卡", "Driverless high-speed NIC for macOS / Linux")
        case .cdcECM: return L("macOS / 路由器通用兼容模式", "Broad compatibility for macOS / routers")
        case .rndis: return L("Windows 兼容模式", "Windows compatibility mode")
        case .adbOnly: return L("关闭虚拟网卡，仅保留 ADB 连接", "Disable USB Ethernet; keep ADB only")
        }
    }

    var badge: String {
        switch self {
        case .cdcNCM: return L("推荐", "Best")
        case .cdcECM: return L("兼容", "Compat")
        case .rndis: return "Win"
        case .adbOnly: return L("仅调试", "Debug")
        }
    }
}

enum StickWorkMode: String, CaseIterable, Identifiable {
    case usbDirect = "仅 USB"
    case wifiHotspot = "仅热点"
    case hybrid = "USB + 热点"

    var id: String { rawValue }

    var apiValue: String {
        switch self {
        case .usbDirect: return "usb_direct"
        case .wifiHotspot: return "wifi_hotspot"
        case .hybrid: return "hybrid"
        }
    }

    var symbol: String {
        switch self {
        case .usbDirect: return "cable.connector"
        case .wifiHotspot: return "personalhotspot"
        case .hybrid: return "dot.radiowaves.left.and.right"
        }
    }

    var title: String {
        switch self {
        case .usbDirect: return L("仅 USB", "USB Only")
        case .wifiHotspot: return L("仅热点", "Hotspot Only")
        case .hybrid: return L("USB + 热点", "USB + Hotspot")
        }
    }

    var detail: String {
        switch self {
        case .usbDirect: return L("关闭无线热点，发热更低", "Wi-Fi hotspot off for lower heat")
        case .wifiHotspot: return L("仅开启 2.4 GHz 热点，关闭 USB 网卡", "2.4 GHz hotspot only; USB NIC off")
        case .hybrid: return L("Mac 有线直连，同时共享无线热点", "USB tethering to Mac plus 2.4 GHz hotspot")
        }
    }
}

enum TransportChannel: String {
    case stickdHTTP = "本地直连"
    case usbEthernet = "USB 网卡"
    case adbLive = "ADB 连接"
    case adbBridge = "ADB 通道"
    case mock = "演示模式"
    case disconnected = "未连接"

    var label: String {
        switch self {
        case .stickdHTTP: return L("本地直连", "Local HTTP")
        case .usbEthernet: return L("USB 网卡", "USB Ethernet")
        case .adbLive: return L("ADB 连接", "ADB Live")
        case .adbBridge: return L("ADB 通道", "ADB Bridge")
        case .mock: return L("演示模式", "Demo")
        case .disconnected: return L("未连接", "Disconnected")
        }
    }

    var color: Color {
        switch self {
        case .stickdHTTP, .usbEthernet, .adbLive: return .green
        case .adbBridge: return .orange
        case .mock: return .blue
        case .disconnected: return .secondary
        }
    }
}

enum VoiceCapabilityState: String {
    case signalingReadyNoAudio = "语音信令已就绪，支持拨号、来电提醒、接听/挂断与 DTMF；当前系统内核未包含音频声卡，暂无法传输声音。"
    case csFallbackOnly = "语音信令与音频通道均已就绪。"
    case untested = "等待基带注册语音网络。"
    case unavailable = "未检测到 SIM 卡，当前仅支持紧急呼叫。"

    var localizedText: String {
        switch self {
        case .signalingReadyNoAudio:
            return L(rawValue, "Voice signaling ready (dial, ring alert, answer/hangup, DTMF). No audio soundcard in kernel; voice audio is unavailable.")
        case .csFallbackOnly:
            return L(rawValue, "Voice signaling and audio path ready.")
        case .untested:
            return L(rawValue, "Waiting for modem voice registration.")
        case .unavailable:
            return L(rawValue, "No SIM detected; emergency calls only.")
        }
    }
}

enum WireGuardEgressMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case off = "关闭"
    case homeOnly = "仅内网"
    case globalHome = "全局出口"

    var id: String { rawValue }

    var apiValue: String {
        switch self {
        case .off: return "off"
        case .homeOnly: return "home"
        case .globalHome: return "global"
        }
    }

    var shortLabel: String {
        switch self {
        case .off: return L("关闭", "Off")
        case .homeOnly: return L("仅内网", "Home LAN")
        case .globalHome: return L("全局出口", "Global Exit")
        }
    }

    var detail: String {
        switch self {
        case .off:
            return L("直接通过 4G 访问公网，不启用隧道。", "Direct 4G internet access without WireGuard tunnel.")
        case .homeOnly:
            return L("内网网段经 WireGuard 回连家中，其余流量直出 4G。", "Home subnets route via WireGuard; all other traffic uses 4G directly.")
        case .globalHome:
            return L("全部流量经家中网关出口，并自动使用家中 DNS。", "All traffic exits through your home gateway using home DNS.")
        }
    }

    init(apiValue: String) {
        switch apiValue.lowercased() {
        case "global": self = .globalHome
        case "home": self = .homeOnly
        default: self = .off
        }
    }
}

struct LiveCallRecord: Identifiable, Hashable, Sendable {
    let id: String
    let number: String
    let direction: String   // "incoming" | "outgoing"
    let state: String       // "dialing" | "ringing-out" | "ringing-in" | "active" | "terminated"
    let stateReason: String
    let audioPort: String

    var isIncoming: Bool { direction.lowercased() == "incoming" }
    var isRingingIn: Bool { state.lowercased() == "ringing-in" }
    var isTerminated: Bool { state.lowercased() == "terminated" }
    var isActiveOrConnecting: Bool {
        let s = state.lowercased()
        return s == "dialing" || s == "ringing-out" || s == "ringing-in" || s == "active" || s == "held" || s == "waiting"
    }

    var stateDisplayName: String {
        switch state.lowercased() {
        case "dialing": return L("正在拨号…", "Dialing…")
        case "ringing-out": return L("对方振铃中…", "Ringing…")
        case "ringing-in": return L("来电振铃", "Incoming Call")
        case "active": return L("通话中", "Active")
        case "held": return L("通话保持", "On Hold")
        case "waiting": return L("来电等待", "Call Waiting")
        case "terminated":
            return stateReason.isEmpty ? L("已结束", "Ended") : L("已结束（\(stateReason)）", "Ended (\(stateReason))")
        default:
            return state.isEmpty ? L("未知状态", "Unknown") : state
        }
    }
}

struct TrafficSample: Identifiable, Hashable {
    let id = UUID()
    let timestamp: Date
    let downloadMbps: Double
    let uploadMbps: Double
}

struct DailyTrafficPoint: Identifiable, Hashable, Sendable {
    var id: String { date }
    let date: String // YYYY-MM-DD
    let rxBytes: UInt64
    let txBytes: UInt64

    var totalMB: Double {
        Double(rxBytes + txBytes) / 1_048_576.0
    }

    var shortDate: String {
        let parts = date.split(separator: "-")
        if parts.count == 3 {
            return "\(parts[1])/\(parts[2])"
        }
        return date
    }
}

struct RFMetrics: Hashable {
    var rsrp: Int        // dBm, e.g. -86
    var rsrq: Int        // dB, e.g. -9
    var sinr: Double     // dB, e.g. 16.4
    var band: String     // e.g. "Band 3 (1800 MHz)"
    var cellID: String   // e.g. "0x04A21F"
    var pci: Int         // e.g. 214
    var networkType: String // e.g. "LTE"

    var signalBars: Int {
        switch rsrp {
        case -85...0: return 4
        case -98 ... -86: return 3
        case -110 ... -99: return 2
        case -120 ... -111: return 1
        default: return 0
        }
    }

    var qualityLabel: String {
        switch signalBars {
        case 4: return L("极佳", "Excellent")
        case 3: return L("良好", "Good")
        case 2: return L("一般", "Fair")
        case 1: return L("较弱", "Weak")
        default: return L("无信号", "No Signal")
        }
    }
}

struct HotspotConfig: Hashable {
    var enabled: Bool
    var ssid: String
    var password: String
    var channel: Int
    var connectedClients: [ConnectedClient]
}

struct ConnectedClient: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var ipAddress: String
    var mac: String = ""
    var signalRSSI: Int
    var rxBytes: UInt64 = 0
    var txBytes: UInt64 = 0
    var blocked: Bool = false
}

struct SMSCommandConfigModel: Codable, Hashable, Sendable {
    var enabled: Bool = false
    var whitelist: [String] = []
    var prefix: String = "#"
}

struct DropzoneFileItem: Identifiable, Codable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let size: Int64
    let modTime: Int64

    enum CodingKeys: String, CodingKey {
        case name, size
        case modTime = "mod_time"
    }
}

struct DropzoneListResponse: Codable, Hashable, Sendable {
    let files: [DropzoneFileItem]
    let totalBytes: UInt64
    let freeBytes: UInt64

    enum CodingKeys: String, CodingKey {
        case files
        case totalBytes = "total_bytes"
        case freeBytes = "free_bytes"
    }
}

struct ScannedWiFiNetwork: Identifiable, Hashable, Sendable, Decodable {
    enum CodingKeys: String, CodingKey { case ssid, signal, security, channel, inUse = "in_use" }
    var id: String { "\(ssid)-\(channel)" }
    let ssid: String
    let signal: Int
    let security: String
    let channel: Int
    let inUse: Bool
}

struct MacServiceOrderItem: Identifiable, Hashable, Sendable {
    var id: String { "\(order)-\(serviceName)" }
    let order: Int
    let serviceName: String
    let device: String
    let isWiFi: Bool
    let isUSBStick: Bool
}

enum WiFiRadioRole: String, Hashable, Sendable {
    case hotspotAP = "热点"
    case clientSTA = "客户端"
    case off = "已关闭"

    var title: String {
        switch self {
        case .hotspotAP: return L("热点", "Hotspot")
        case .clientSTA: return L("客户端", "Client")
        case .off: return L("已关闭", "Off")
        }
    }
}

enum HomeRoutingMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case splitHomeOnly = "仅内网分流"
    case full4GAndHome = "全部流量"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .splitHomeOnly: return L("仅内网分流", "Split (Home Only)")
        case .full4GAndHome: return L("全部流量", "Full 4G + Home")
        }
    }

    var detail: String {
        switch self {
        case .splitHomeOnly:
            return L("不下发默认网关，仅将下方内网网段指向设备，公网继续走 Mac Wi-Fi。", "No default gateway advertised; only home subnets route via USB while internet stays on Mac Wi-Fi.")
        case .full4GAndHome:
            return L("下发默认网关与内网路由，Mac 全部流量经由设备转发。", "Advertises default gateway and home routes; all Mac traffic routes through the stick.")
        }
    }
}

struct SMSMessage: Identifiable, Hashable {
    let id = UUID()
    let sender: String
    let body: String
    let date: Date
    let isIncoming: Bool
    var isRead: Bool
    var storageKey: String = ""
    var modemSMSID: String = ""
    var sim = ""
    var delivery = ""

    var extractedOTP: String? {
        guard isIncoming else { return nil }
        let keywords = ["验证码", "校验码", "动态码", "code", "OTP", "PIN"]
        guard keywords.contains(where: { body.localizedCaseInsensitiveContains($0) }) else {
            return nil
        }
        let pattern = #"(?<!\d)(\d{4,8})(?!\d)"#
        if let range = body.range(of: pattern, options: .regularExpression) {
            return String(body[range])
        }
        return nil
    }
}

struct SMSThread: Identifiable, Hashable {
    var id: String { contact }
    let contact: String
    var displayName: String
    var messages: [SMSMessage]

    var lastMessage: SMSMessage? { messages.last }
    var unreadCount: Int { messages.filter { $0.isIncoming && !$0.isRead }.count }
}

struct DiagnosticLogEntry: Identifiable, Hashable {
    let id = UUID()
    let date: Date
    let level: Level
    let message: String

    enum Level: String {
        case info = "INFO"
        case ok = "OK"
        case warn = "WARN"

        var color: Color {
            switch self {
            case .info: return .secondary
            case .ok: return .green
            case .warn: return .orange
            }
        }
    }
}

struct StickDevice: Identifiable, Hashable {
    let id: String              // Built-in tag or local pairing identifier
    var label: String           // Physical tag
    var nickname: String
    var accentHex: String
    var adbSerial: String?
    var boardID: String
    var isLiveHardware: Bool
    var boardHint: String
    var firmwareVersion: String
    var modemRevision: String
    var kernelVersion: String
    var uptimeSeconds: Int
    var cpuMHz: Int
    var diskSummary: String
    var isConnected: Bool
    var transport: TransportChannel
    var modemState: String
    var modemFailedReason: String
    var registrationState: String
    var operatorCode: String
    var dataEnabled: Bool
    var dataRoaming: Bool
    var supportedBands: [String]
    var activeUSBFunctions: [String]
    var carrier: String
    var apn: String
    var ipAddress: String
    var managementIP: String
    var wifiIP: String
    var hotspotFingerprint = ""
    var latencyMs: Int
    var airplaneMode: Bool
    var preferAsMacPrimaryRoute: Bool
    var socks5Running: Bool
    var socks5Port: Int
    var homeSubnets: [String]
    var homeRoutingMode: HomeRoutingMode
    var homeDNSServer: String
    var homeDNSSuffixes: [String]
    var vpnStatusSummary: String
    var wgInstalled: Bool
    var wgConfigured: Bool
    var wgActive: Bool
    var wgEgressMode: WireGuardEgressMode
    var wgConfigPreview: String
    var liveCalls: [LiveCallRecord]
    var imei: String
    var ownNumber: String
    var iccid: String
    var imsi: String
    var simOperatorName: String
    var earfcn: Int
    var tac: String
    var currentBands: [String]
    var allowedMode: String
    var ledsMuted: Bool
    var todayUsedMB: Double
    var sessionUsedMB: Double
    var dailyTraffic: [DailyTrafficPoint]
    var mssClampingActive: Bool
    var flashGuardEnabled: Bool
    var sshWeakPasswordWarn: Bool
    var webPIN: String
    var powerSource: String
    var systemTimeDriftSec: Int
    var smsArchiveCount: Int
    var webhookURL: String
    var webhookKind: String
    var autoCleanSIMSlots: Bool
    var lpacInstalled: Bool
    var euiccMessage: String
    var backupStatus: ModemBackupStatus
    var wifiRole: WiFiRadioRole
    var connectedSTASSID: String
    var usbProtocol: USBProtocolMode
    var workMode: StickWorkMode
    var activeSIMSlot: Int      // 1 = external, 2 = onboard
    var supportsDualSIMSwitch: Bool
    var agentSyncState: AgentSyncState
    var installedAgentSHA: String
    var agentCapabilities: [String]
    /// Whether the running stickd advertises a capability. Demo sticks support everything.
    func supports(_ capability: String) -> Bool {
        !isLiveHardware || agentCapabilities.contains(capability)
    }
    var hasSoundCard: Bool
    var voiceEmergencyOnly: Bool
    var sensorValues = ""
    var temperatureC: Double
    var thermalZones: [String: Double] = [:]
    var watchdogActive: Bool = false
    var watchdogTimeoutSec: Int = 0
    var hwButtonReady: Bool = false
    var bamDmuxNoPM: Bool = false
    var usbHIDActive: Bool = false
    var hidJigglerActive: Bool = false
    var usbMassStorageActive: Bool = false
    var usbMassStorageRO: Bool = true
    var usbDriveSizeMB: Int = 512
    var usbDriveUsedMB: Int = 0
    var usbACMActive: Bool = false
    var ttlFixValue: Int = 0
    var hotspotLimitMbps: Int = 0
    var blockedMACs: [String] = []
    var nftAvailable: Bool = false
    var smartHealEnabled: Bool = true
    var smartHealCount: Int = 0
    var lastSmartHealAt: Int64 = 0
    var lastSmartHealReason: String = ""
    var smsCommandsEnabled: Bool = false
    var dropzoneFileCount: Int = 0
    var dropzoneUsedBytes: UInt64 = 0
    var memoryUsedMB: Int
    var memoryTotalMB: Int
    var monthlyUsedGB: Double
    var monthlyLimitGB: Double
    var currentDownloadMbps: Double
    var currentUploadMbps: Double
    var rf: RFMetrics
    var hotspot: HotspotConfig
    var voiceCapability: VoiceCapabilityState
    var smsThreads: [SMSThread]
    var trafficHistory: [TrafficSample]
    var logs: [DiagnosticLogEntry]

    var dataAllowed = false
    var webhookFilter = ""
    var simKey = ""
    var networkEvents: [NetworkEvent] = []
    var homeReachable: Bool?
    var cellularReachable: Bool?
    var wgHandshake: Int64 = 0
    var trialUntil: Int64 = 0
    var archiveError = ""
    var trafficWarning = ""
    var wwanIPv6 = ""
    var standalone = ""
    var sequence: UInt64 = 0
    var freshRF = false
    var lastUpdate: Date?
    var paths = PathReport()

    var totalUnreadSMS: Int {
        smsThreads.reduce(0) { $0 + $1.unreadCount }
    }

    var isRoaming: Bool {
        registrationState.lowercased() == "roaming"
    }

    /// True during the first 90 seconds after cold boot while MSM8916 baseband initializes or auto-heals.
    var isBasebandBooting: Bool {
        isConnected && isLiveHardware && uptimeSeconds > 0 && uptimeSeconds < 90 && !airplaneMode &&
        (modemState == "unknown" || modemState == "initializing" || (modemState == "failed" && modemFailedReason == "sim-missing"))
    }

    var registrationLabel: String {
        switch registrationState.lowercased() {
        case "home": return L("本地网络", "Home")
        case "roaming": return L("漫游中", "Roaming")
        case "searching": return L("搜网中", "Searching")
        case "denied": return L("拒绝注册", "Denied")
        case "idle": return L("空闲", "Idle")
        default: return registrationState.isEmpty ? "—" : registrationState
        }
    }

    var formattedUptime: String {
        let mins = uptimeSeconds / 60
        if mins < 60 { return L("\(mins) 分钟", "\(mins)m") }
        let hrs = mins / 60
        if hrs < 24 { return L("\(hrs) 小时 \(mins % 60) 分", "\(hrs)h \(mins % 60)m") }
        return L("\(hrs / 24) 天 \(hrs % 24) 小时", "\(hrs / 24)d \(hrs % 24)h")
    }

    var powerSourceLabel: String {
        switch powerSource {
        case "usb_host": return L("USB 主机", "USB Host")
        case "power_bank": return L("独立供电", "Power Bank")
        default: return "—"
        }
    }

    static func maskSensitive(_ value: String, keepPrefix: Int = 4, keepSuffix: Int = 3) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "—", trimmed != "--" else { return "—" }
        guard trimmed.count > keepPrefix + keepSuffix + 2 else { return trimmed }
        let start = trimmed.prefix(keepPrefix)
        let end = trimmed.suffix(keepSuffix)
        let stars = String(repeating: "•", count: min(8, trimmed.count - keepPrefix - keepSuffix))
        return "\(start)\(stars)\(end)"
    }

    static func formatDataAmount(gb: Double) -> String {
        if gb < 0.001 { return "0 MB" }
        if gb < 1.0 { return String(format: "%.1f MB", gb * 1024.0) }
        return String(format: "%.2f GB", gb)
    }

    static func formatDataAmount(mb: Double) -> String {
        if mb < 0.1 { return "0 MB" }
        if mb >= 1024.0 { return String(format: "%.2f GB", mb / 1024.0) }
        return String(format: "%.1f MB", mb)
    }

    var isSIMMissing: Bool {
        modemFailedReason.localizedCaseInsensitiveContains("sim-missing")
    }

    var accentColor: Color {
        switch accentHex {
        case "blue": return .blue
        case "teal": return .teal
        case "indigo": return .indigo
        default: return .accentColor
        }
    }
}
