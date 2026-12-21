import Foundation

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case en
    case zhHans = "zh-Hans"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L("跟随系统", "System Default")
        case .en: return "English"
        case .zhHans: return "简体中文"
        }
    }

    var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        case .en: return Locale(identifier: "en_US")
        case .zhHans: return Locale(identifier: "zh_Hans_CN")
        }
    }
}

enum L10n {
    @TaskLocal static var overrideLanguage: AppLanguage?
    private static let lock = NSLock()
    private static let defaultsKey = "mysticks.language"
    private nonisolated(unsafe) static var cached: AppLanguage = {
        let raw = UserDefaults.standard.string(forKey: defaultsKey) ?? AppLanguage.system.rawValue
        return AppLanguage(rawValue: raw) ?? .system
    }()

    static func loadPersistedLanguage() -> AppLanguage {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    static func setLanguage(_ lang: AppLanguage, persist: Bool = true) {
        lock.lock()
        cached = lang
        lock.unlock()
        if persist {
            UserDefaults.standard.set(lang.rawValue, forKey: defaultsKey)
        }
    }

    static var isEnglish: Bool {
        let lang: AppLanguage
        if let ov = overrideLanguage {
            lang = ov
        } else {
            lock.lock()
            lang = cached
            lock.unlock()
        }
        switch lang {
        case .en: return true
        case .zhHans: return false
        case .system:
            let pref = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return !pref.hasPrefix("zh")
        }
    }

    /// Translates dynamic text emitted by stickd (timeline events, preflight titles/details,
    /// protocol labels, and API errors) into natural English when English mode is active.
    static func translateDynamic(_ raw: String) -> String {
        guard isEnglish, !raw.isEmpty else { return raw }
        if let exact = exactMap[raw] { return exact }

        // Pattern-based translations for dynamic stickd timeline & status strings
        var s = raw
        let prefixReplacements: [(String, String)] = [
            ("蜂窝状态 · ", "Cellular state · "),
            ("回家出口 · ", "Home tunnel · "),
            ("白名单短信指令：执行 ", "SMS command: executed "),
            ("零流量快传：已存入 ", "LAN Dropzone: saved "),
            ("硬件实验箱：已开启蜂窝出口 TTL=", "Hardware Lab: outbound TTL spoof enabled: TTL="),
            ("硬件实验箱：已通过 USB 虚拟键盘键入 ", "Hardware Lab: typed via USB HID keyboard: "),
            ("热点管控：已将热点访客限速设为 ", "Hotspot guard: guest speed limit set to "),
            ("热点管控：已拉黑并踢出设备 ", "Hotspot guard: blocked & kicked "),
            ("热点管控：已解除拉黑 ", "Hotspot guard: unblocked "),
            ("已开启白名单短信指令（白名单 ", "SMS remote commands enabled (whitelist "),
            ("硬件实验箱：已重建 ", "Hardware Lab: rebuilt "),
        ]
        for (zh, en) in prefixReplacements where s.hasPrefix(zh) {
            s = en + s.dropFirst(zh.count)
        }
        let inlineReplacements: [(String, String)] = [
            (" 伪装", ""),
            (" 次按键", " keystrokes"),
            (" 个号码）", " numbers)"),
            (" FAT32 应急 U 盘镜像", " FAT32 emergency USB drive"),
            ("仅 ADB 调试", "ADB Debug Only"),
            ("未配置", "Unconfigured"),
            ("未启用", "Disabled"),
            ("未连接", "Disconnected"),
            ("连接中", "Connecting"),
            ("未知", "Unknown"),
            ("已连接", "Connected"),
            ("已开启", "Enabled"),
            ("已关闭", "Disabled"),
            ("已启用", "Enabled"),
            ("正常", "OK"),
            ("异常", "Error"),
            ("待验证", "Pending"),
            ("可达", "Reachable"),
            ("未响应", "Unreachable"),
            ("无 SIM 卡", "No SIM"),
            ("未插卡", "No SIM"),
            ("请检查", "Check SIM"),
            ("秒", "s"),
        ]
        for (zh, en) in inlineReplacements {
            if s.contains(zh) {
                s = s.replacingOccurrences(of: zh, with: en)
            }
        }
        return s
    }

    private static let exactMap: [String: String] = [
        // Common stickd preflight titles & statuses
        "热点加密": "Hotspot WPA2",
        "热点密码": "Hotspot Password",
        "蜂窝网络": "Cellular Link",
        "蜂窝直连": "Cellular Reachability",
        "回家隧道": "Home WireGuard",
        "回家探测": "Home Reachability",
        "时钟同步": "RTC Clock Sync",
        "时钟": "Clock",
        "闪存保护": "Flash Guard",
        "内存日志": "RAM Journal",
        "存储空间": "Storage Space",
        "系统内存": "System Memory",
        "管理 PIN": "Web Console PIN",
        "SSH 安全": "SSH Security",
        "短信归档": "SMS Archive",
        "数据漫游": "Data Roaming",
        "独立供电": "Standalone Mode",
        "USB 协议": "USB Protocol",
        "分流配置": "Split Routing",
        "TCP MSS": "TCP MSS Clamping",
        "硬件看门狗": "HW Watchdog",
        "机身温度": "SoC Temperature",
        "仅 ADB 调试": "ADB Debug Only",

        // Common stickd timeline events
        "蜂窝直连恢复": "Cellular connectivity restored",
        "蜂窝正常，家庭探测未响应": "Cellular OK; home tunnel probe timed out",
        "蜂窝直连未通过，等待复查": "Cellular probe failed; awaiting re-check",
        "智能自愈：蜂窝承载异常，尝试重新拨号": "Smart Heal: bearer degraded, redialing modem",
        "智能自愈：基带数据通道卡死，正在阶梯重置恢复": "Smart Heal: baseband channel wedged, cycling modem",
        "智能自愈：SIM 初始化异常，已尝试恢复": "Smart Heal: SIM init fault, recovery triggered",
        "SIM 初始化异常，已尝试恢复": "SIM init fault; recovery triggered",
        "已恢复回家隧道": "Home WireGuard tunnel restored",
        "网络试用中，90 秒内需确认": "Network trial active (confirm within 90s)",
        "已确认网络配置": "Network changes confirmed",
        "试用已超时并自动回退": "Network trial expired and rolled back",
        "短信归档或清理未完成": "SMS archive or slot cleanup pending retry",
        "热点证书不可用，请检查设备存储": "Hotspot TLS certificate unavailable; check storage",
        "硬件实验箱：已触发 USB 虚拟鼠标微移": "Hardware Lab: triggered USB HID mouse jiggle",
        "硬件实验箱：已开启自动防锁屏（45s 微移）": "Hardware Lab: keep-awake jiggler enabled (45s)",
        "硬件实验箱：已关闭自动防锁屏": "Hardware Lab: keep-awake jiggler disabled",
        "硬件实验箱：已关闭蜂窝出口 TTL 伪装": "Hardware Lab: outbound TTL spoof disabled",
        "热点管控：已取消访客限速": "Hotspot guard: guest speed limit removed",
        "已开启智能基带故障自愈（仅连续异常时阶梯恢复）": "Smart baseband self-heal enabled",
        "已暂停智能基带故障自愈": "Smart baseband self-heal paused",
        "已关闭白名单短信指令": "SMS remote commands disabled",

        // Common stickd API errors
        "请使用已连接的 Mac 操作": "Requires paired Mac over USB ADB",
        "请重新连接并验证设备": "Please reconnect and verify the stick",
        "请先确认或回退试用配置": "Confirm or roll back the active network trial first",
        "请先关闭「USB 应急 U 盘」开关（并在访达推出磁盘）后再重建或调整容量": "Disable USB Drive (and eject in Finder) before rebuilding or resizing",
        "文件名不能为空": "Filename cannot be empty",
        "文件名包含非法字符": "Filename contains invalid characters",
        "文件不存在": "File not found",
        "单文件上限 512 MB": "Maximum file size is 512 MB",
        "输入内容不能为空": "Input text cannot be empty",
        "单次键入上限 512 字符": "Maximum 512 characters per HID type request",
        "结果待确认，请先刷新设备记录，勿重复提交": "Result pending; refresh device status before retrying",
    ]
}

@inline(__always)
func L(_ zh: String, _ en: String) -> String {
    L10n.isEnglish ? en : zh
}
