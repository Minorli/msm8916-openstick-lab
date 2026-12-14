import Foundation
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case overview = "概览"
    case modes = "网络与模式"
    case messages = "短信"
    case phone = "通话"
    case lab = "射频与实验室"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.67percent"
        case .modes: return "slider.horizontal.3"
        case .messages: return "message.fill"
        case .phone: return "phone.fill"
        case .lab: return "waveform.path.ecg"
        }
    }
}

enum USBProtocolMode: String, CaseIterable, Identifiable {
    case cdcNCM = "CDC NCM"
    case cdcECM = "CDC ECM"
    case rndis = "RNDIS"
    case adbOnly = "仅 ADB 调试"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .cdcNCM: return "macOS / Linux 原生免驱高速网卡（推荐）"
        case .cdcECM: return "macOS / 路由器通用兼容网卡"
        case .rndis: return "Windows 兼容模式（macOS 默认无驱）"
        case .adbOnly: return "关闭虚拟网卡，仅保留调试通道"
        }
    }

    var badge: String {
        switch self {
        case .cdcNCM: return "推荐"
        case .cdcECM: return "兼容"
        case .rndis: return "Win"
        case .adbOnly: return "维护"
        }
    }
}

enum StickWorkMode: String, CaseIterable, Identifiable {
    case usbDirect = "USB 直连上网"
    case wifiHotspot = "Wi-Fi 热点"
    case hybrid = "USB + 热点共存"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .usbDirect: return "cable.connector"
        case .wifiHotspot: return "personalhotspot"
        case .hybrid: return "dot.radiowaves.left.and.right"
        }
    }

    var detail: String {
        switch self {
        case .usbDirect: return "关闭 Wi-Fi 射频，功耗最低、发热最轻"
        case .wifiHotspot: return "独立发射 2.4GHz 热点供手机和平板接入"
        case .hybrid: return "Mac 有线高速上网，同时为周边设备共享热点"
        }
    }
}

enum TransportChannel: String {
    case stickdHTTP = "stickd 毫秒直连"
    case usbEthernet = "USB NCM 直连"
    case adbLive = "ADB 实时直连"
    case adbBridge = "ADB 兜底通道"
    case mock = "演示模拟引擎"
    case disconnected = "未连接"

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
    case signalingReadyNoAudio = "通话信令已就绪（支持真实拨号、来电提醒、接听/挂断与 DTMF 按键）；当前内核无 ALSA q6voice 声卡，暂无法双向传输声音"
    case csFallbackOnly = "已检测到音频通路与语音信令（支持语音通话）"
    case untested = "待实机检测（请插入支持语音业务的 SIM 卡）"
    case unavailable = "未检测到可用 SIM 卡（仅紧急呼叫模式）"
}

enum WireGuardEgressMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case off = "直出 4G（关）"
    case homeOnly = "仅回家内网"
    case globalHome = "全局走家里（科学上网）"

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
        case .off: return "直出 4G"
        case .homeOnly: return "仅回家"
        case .globalHome: return "全局回家"
        }
    }

    var detail: String {
        switch self {
        case .off:
            return "关闭 WireGuard；全部公网流量直接走 4G，延迟最低、最省电（不访问家里内网）。"
        case .homeOnly:
            return "仅家里内网段（如 172.16.0.0/24）走 WireGuard 回家，其余公网直出 4G（是否科学上网由本机代理决定）。"
        case .globalHome:
            return "棒子、Mac 及连棒子热点的手机全部流量走家里 OpenWrt 出口（自动复用家里科学上网与内网访问，DNS 自动切家里防污染）。"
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
        case "dialing": return "正在拨号…"
        case "ringing-out": return "对方振铃中…"
        case "ringing-in": return "来电振铃"
        case "active": return "通话中"
        case "held": return "通话保持"
        case "waiting": return "来电等待"
        case "terminated":
            return stateReason.isEmpty ? "已结束" : "已结束（\(stateReason)）"
        default:
            return state.isEmpty ? "未知状态" : state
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
    var band: String     // e.g. "B3 (1800 MHz)"
    var cellID: String   // e.g. "0x04A21F"
    var pci: Int         // e.g. 214
    var networkType: String // e.g. "LTE+"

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
        case 4: return "极佳"
        case 3: return "良好"
        case 2: return "一般"
        case 1: return "较弱"
        default: return "无信号"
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
    var signalRSSI: Int
}

struct ScannedWiFiNetwork: Identifiable, Hashable, Sendable {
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
    case hotspotAP = "热点 AP 模式"
    case clientSTA = "Wi-Fi 客户端 (STA)"
    case off = "已关闭"
}

enum HomeRoutingMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case splitHomeOnly = "仅回家走 4G（不抢 Mac Wi-Fi）"
    case full4GAndHome = "全量走 4G（外网 + 回家）"

    var id: String { rawValue }

    var detail: String {
        switch self {
        case .splitHomeOnly:
            return "棒子 DHCP 不下发默认网关，仅通过 Option 121 下发回家网段；换任何新 Mac 零配置也不抢 Wi-Fi"
        case .full4GAndHome:
            return "棒子 DHCP 下发默认网关 (0.0.0.0/0) 与回家网段；无 Wi-Fi 或需要全量走 4G 时使用"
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
    let id: String              // "1917" / "1679"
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
    var supportedBands: [String]
    var activeUSBFunctions: [String]
    var carrier: String
    var apn: String
    var ipAddress: String
    var managementIP: String
    var wifiIP: String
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
    var activeSIMSlot: Int      // 1 = external, 2 = eSIM/onboard
    var supportsDualSIMSwitch: Bool
    var agentSyncState: AgentSyncState
    var installedAgentSHA: String
    var agentCapabilities: [String]
    var hasSoundCard: Bool
    var voiceEmergencyOnly: Bool
    var temperatureC: Double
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

    var totalUnreadSMS: Int {
        smsThreads.reduce(0) { $0 + $1.unreadCount }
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
        if gb < 0.001 {
            return "0 MB"
        }
        if gb < 1.0 {
            return String(format: "%.1f MB", gb * 1024.0)
        }
        return String(format: "%.2f GB", gb)
    }

    static func formatDataAmount(mb: Double) -> String {
        if mb < 0.1 { return "0 MB" }
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.1f MB", mb)
    }

    var isSIMMissing: Bool {
        modemFailedReason.localizedCaseInsensitiveContains("sim-missing") || modemState == "failed"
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
