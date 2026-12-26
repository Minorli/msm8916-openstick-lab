import Foundation
import Darwin

struct PathReport: Hashable, Sendable {
    var checked = Date.distantPast
    var defaultInterface = ""
    var internet = ""
    var domestic = ""
    var virtualTunnelInterface: String { [internet, domestic, defaultInterface].first { $0.hasPrefix("utun") } ?? "" }
    var virtualRoute: Bool { !virtualTunnelInterface.isEmpty }
    var homeHijackedByTUN: Bool { !target.isEmpty && home.hasPrefix("utun") }
    var physicalDefaultIsUSB: Bool { !usb.isEmpty && defaultInterface == usb }
    var hasOtherPhysicalDefault: Bool { !defaultInterface.isEmpty && !defaultInterface.hasPrefix("utun") && defaultInterface != usb }
    var home = ""
    var usb = ""
    var target = ""
    var usbHasDefaultLease = false
    var viaUSB: Bool { !usb.isEmpty && home == usb }
    var caption: String {
        guard !internet.isEmpty else { return L("等待路由", "Waiting for routes") }
        let net = virtualRoute && !defaultInterface.isEmpty && !defaultInterface.hasPrefix("utun")
            ? L("\(internet) 经 \(defaultInterface)", "\(internet) via \(defaultInterface)") : internet
        return L("公网 \(net)  ·  家庭 \(viaUSB ? "经 USB" : (home.isEmpty ? "待验证" : home))",
                 "Internet \(net)  ·  Home \(viaUSB ? "via USB" : (home.isEmpty ? "Pending" : home))")
    }
    static func homeTarget(_ dns: String, _ networks: [String]) -> String {
        if inet_addr(dns) != INADDR_NONE && !dns.isEmpty { return dns }
        for cidr in networks {
            let parts = cidr.split(separator: "/")
            guard parts.count == 2, let bits = Int(parts[1]), (1...30).contains(bits) else { continue }
            let ip = String(parts[0])
            guard inet_addr(ip) != INADDR_NONE else { continue }
            let address = in_addr(s_addr: (UInt32(bigEndian: inet_addr(ip)) | 1).bigEndian)
            return String(cString: inet_ntoa(address))
        }
        return ""
    }
}

enum WiFiL3State: String, Equatable, Sendable {
    case healthy
    case captivePortal
    case noInternet
    case disconnected

    var isHealthy: Bool { self == .healthy }

    var label: String {
        switch self {
        case .healthy: return L("Wi-Fi 在线", "Wi-Fi Online")
        case .captivePortal: return L("Wi-Fi 需网页认证", "Wi-Fi Captive Portal")
        case .noInternet: return L("Wi-Fi 无外网", "Wi-Fi No Internet")
        case .disconnected: return L("Wi-Fi 已断开", "Wi-Fi Offline")
        }
    }

    var symbol: String {
        switch self {
        case .healthy: return "wifi"
        case .captivePortal, .noInternet: return "wifi.exclamationmark"
        case .disconnected: return "wifi.slash"
        }
    }
}

enum WiFiL3ProbeOutcome: Equatable, Sendable {
    case ok
    case captivePortal
    case unreachable
}

/// Debounced L3 health tracker for Mac Wi-Fi (requires 2 consecutive failures to declare
/// Wi-Fi dead/captive-portal, and 2 consecutive passes to declare recovery).
struct WiFiL3HealthTracker: Sendable {
    private(set) var state: WiFiL3State = .healthy
    private var consecutiveFailures = 0
    private var consecutivePasses = 0

    mutating func reset(associated: Bool) {
        consecutiveFailures = 0
        consecutivePasses = 0
        state = associated ? .healthy : .disconnected
    }

    @discardableResult
    mutating func record(_ outcome: WiFiL3ProbeOutcome) -> WiFiL3State {
        switch outcome {
        case .ok:
            consecutiveFailures = 0
            if state == .healthy {
                consecutivePasses = 0
            } else {
                consecutivePasses += 1
                if consecutivePasses >= 2 {
                    state = .healthy
                    consecutivePasses = 0
                }
            }
        case .captivePortal:
            consecutivePasses = 0
            consecutiveFailures += 1
            if consecutiveFailures >= 2 {
                state = .captivePortal
            }
        case .unreachable:
            consecutivePasses = 0
            consecutiveFailures += 1
            if consecutiveFailures >= 2 {
                state = .noInternet
            }
        }
        return state
    }
}

actor PathInspector {
    private func read(_ file: String, _ args: [String], timeout: TimeInterval = 3) -> String {
        guard let result = try? ProcessRunner.run(file, args, timeout: timeout) else { return "" }
        return String(decoding: result.stdout, as: UTF8.self)
    }

    /// Probes real L3 internet reachability directly through macOS's Wi-Fi interface (using
    /// curl --interface / IP_BOUND_IF, bypassing USB 4G default routes and Clash/VPN TUN).
    func probeWiFiInternet(interface iface: String) -> WiFiL3ProbeOutcome {
        guard !iface.isEmpty else { return .unreachable }
        // 1. Apple captive-portal check via literal IP (no DNS dependency; detects 302/HTML hotel portal hijacks).
        if let res = try? ProcessRunner.run("/usr/bin/curl", [
            "--interface", iface, "-sS", "--connect-timeout", "2.5", "--max-time", "3.5",
            "--resolve", "captive.apple.com:80:17.253.144.10",
            "-w", "\n__CODE__=%{http_code}",
            "http://captive.apple.com/hotspot-detect.html"
        ], timeout: 4.5), res.status == 0 {
            let out = String(decoding: res.stdout, as: UTF8.self)
            let outcome = Self.evaluateCaptiveResponse(out)
            if outcome == .ok || outcome == .captivePortal {
                return outcome
            }
        }
        // 2. Fallback: cert-verified HTTPS to literal public IPs (AliDNS for CN + Cloudflare for overseas).
        // Hotel captive portals cannot forge valid TLS certificates for these IPs.
        for url in ["https://223.5.5.5/", "https://1.1.1.1/"] {
            if let res = try? ProcessRunner.run("/usr/bin/curl", [
                "--interface", iface, "-sS", "-o", "/dev/null",
                "--connect-timeout", "2.5", "--max-time", "3.5",
                "-w", "%{http_code}", url
            ], timeout: 4.5), res.status == 0 {
                let code = Int(String(decoding: res.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                if (200...499).contains(code) {
                    return .ok
                }
            }
        }
        return .unreachable
    }

    /// Probes real HTTPS internet reachability through macOS's active default stack
    /// (INCLUDING any active Clash/VPN TUN interface such as utun7).
    /// Used after Full 4G -> Split transitions to catch upstream mihomo/sing-tun
    /// Darwin monitor bugs (#3510) where default route moved back to Wi-Fi yet TUN
    /// stayed bound to the gatewayless USB NIC and resets all outbound TLS traffic.
    func probeDefaultStackInternet() -> Bool {
        for url in ["https://www.baidu.com", "https://223.5.5.5/"] {
            if let res = try? ProcessRunner.run("/usr/bin/curl", [
                "-sS", "-o", "/dev/null",
                "--connect-timeout", "3", "--max-time", "4.5",
                "-w", "%{http_code}", url
            ], timeout: 5.5), res.status == 0 {
                let code = Int(String(decoding: res.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                if (200...499).contains(code) {
                    return true
                }
            }
        }
        return false
    }

    /// Measures direct physical HTTPS RTT (ms) through a specific macOS interface (e.g. `en0`),
    /// bypassing Clash/VPN TUN so bottleneck attribution separates hotel Wi-Fi from proxy nodes.
    func probeInterfaceLatencyMs(interface iface: String, url: String = "https://223.5.5.5/") -> Double? {
        guard !iface.isEmpty else { return nil }
        guard let res = try? ProcessRunner.run("/usr/bin/curl", [
            "--interface", iface, "-sS", "-o", "/dev/null",
            "--connect-timeout", "3", "--max-time", "4",
            "-w", "%{http_code} %{time_total}", url
        ], timeout: 5.0), res.status == 0 else {
            return nil
        }
        let parts = String(decoding: res.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
        guard parts.count == 2,
              let code = Int(parts[0]), (200...499).contains(code),
              let sec = Double(parts[1]) else {
            return nil
        }
        return sec * 1000.0
    }

    /// Measures average ICMP ping RTT (ms) to a target IP (e.g. home WireGuard gateway `172.16.0.1`).
    func probePingMs(_ host: String) -> Double? {
        guard !host.isEmpty, inet_addr(host) != INADDR_NONE else { return nil }
        guard let res = try? ProcessRunner.run("/sbin/ping", ["-c", "2", "-W", "1500", "-i", "0.3", host], timeout: 5.0),
              res.status == 0 else {
            return nil
        }
        let out = String(decoding: res.stdout, as: UTF8.self)
        return Self.parsePingAverageMs(out)
    }

    static func parsePingAverageMs(_ output: String) -> Double? {
        // Matches macOS ping summary: `round-trip min/avg/max/stddev = 65.554/71.438/82.487/7.819 ms`
        for line in output.split(separator: "\n") where line.contains("=") && line.contains("/") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let rhs = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let stats = rhs.split(separator: " ").first ?? ""
            let vals = stats.split(separator: "/")
            if vals.count >= 2, let avg = Double(vals[1]) {
                return avg
            }
        }
        return nil
    }

    static func evaluateCaptiveResponse(_ raw: String) -> WiFiL3ProbeOutcome {
        guard let marker = raw.range(of: "__CODE__=") else { return .unreachable }
        let codeStr = raw[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let code = Int(codeStr), code > 0 else { return .unreachable }
        let body = String(raw[..<marker.lowerBound])
        if code == 200 && body.contains("<TITLE>Success</TITLE>") {
            return .ok
        }
        if (300...399).contains(code) || code == 200 {
            return .captivePortal
        }
        return .unreachable
    }

    func route(_ ip: String) -> String {
        guard ip == "default" || (!ip.isEmpty && inet_addr(ip) != INADDR_NONE) else { return "" }
        let raw = read("/sbin/route", ["-n", "get", ip])
        for line in raw.split(separator: "\n") where line.contains("interface:") {
            return String(line.split(separator: ":").last ?? "").trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    func dhcpHasDefaultGateway(_ iface: String) -> Bool {
        guard !iface.isEmpty else { return false }
        let pkt = read("/usr/sbin/ipconfig", ["getpacket", iface])
        return Self.packetContainsDefaultGateway(pkt)
    }

    static func packetContainsDefaultGateway(_ pkt: String) -> Bool {
        guard !pkt.isEmpty else { return false }
        if pkt.contains("router (ip_mult):") { return true }
        if pkt.contains("0.0.0.0/0,") { return true }
        return false
    }

    func measure(usb: String, target: String) -> PathReport {
        let iface = route(usb)
        let local = iface.isEmpty ? "" : read("/usr/sbin/ipconfig", ["getifaddr", iface]).trimmingCharacters(in: .whitespacesAndNewlines)
        let direct = !local.isEmpty && Self.contains(usb + "/24", local)
        let validIface = direct ? iface : ""
        let hasLeaseGW = validIface.isEmpty ? false : dhcpHasDefaultGateway(validIface)
        return PathReport(
            checked: Date(),
            defaultInterface: route("default"),
            internet: route("1.1.1.1"),
            domestic: route("223.5.5.5"),
            home: route(target),
            usb: validIface,
            target: target,
            usbHasDefaultLease: hasLeaseGW
        )
    }

    func lookup(_ host: String, networks: [String]) -> String {
        guard host.contains("."), host.range(of: #"^[A-Za-z0-9.-]+$"#, options:.regularExpression) != nil else { return L("请输入完整的家庭域名", "Enter a full home hostname") }
        let out = read("/usr/bin/dscacheutil", ["-q","host","-a","name",host])
        for line in out.split(separator:"\n") where line.hasPrefix("ip_address:") {
            let addr = String(line.split(separator:" ").last ?? "")
            if networks.contains(where: { Self.contains($0, addr) }) {
                return "\(addr)  ·  \(route(addr))"
            }
        }
        return L("未解析到已配置的家庭网段", "Did not resolve to configured home subnets")
    }
    static func contains(_ cidr: String, _ host: String) -> Bool {
        let p = cidr.split(separator:"/")
        guard p.count == 2, inet_addr(String(p[0])) != INADDR_NONE, let n = Int(p[1]), (1...32).contains(n), inet_addr(host) != INADDR_NONE else { return false }
        let mask = UInt32.max << (32-n)
        return UInt32(bigEndian:inet_addr(String(p[0]))) & mask == UInt32(bigEndian:inet_addr(host)) & mask
    }
}

struct PositionResult: Identifiable, Hashable, Codable {
    var id = UUID()
    let name: String
    let cell: String
    var sinr: [Double] = []
    var rsrq: [Int] = []
    var rsrp: [Int] = []
    var link: [Bool] = []
    var median: Double {
        let sorted = sinr.sorted()
        let n = sorted.count
        return n == 0 ? 0 : (sorted[n/2] + sorted[(n-1)/2])/2
    }
    var variation: Int { (rsrq.max() ?? 0) - (rsrq.min() ?? 0) }
    var meanPower: Int { rsrp.reduce(0,+)/max(1,rsrp.count) }
    var score: Double { median - Double(variation) * 0.5 }
    var description: String {
        if sinr.isEmpty { return L("等待基带采样", "Waiting for RF samples") }
        return L(
            String(format: "SINR %.1f dB   ·   RSRP %d dBm   ·   RSRQ 波动 %d dB", median, meanPower, variation),
            String(format: "SINR %.1f dB   ·   RSRP %d dBm   ·   RSRQ jitter %d dB", median, meanPower, variation)
        )
    }
}

enum TravelPreset: String, CaseIterable, Identifiable {
    case hotel = "酒店办公"
    case mobile = "移动办公"
    case global = "全局回家"
    case power = "充电宝"
    case inbox = "独立收信"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .hotel: return "building.2"
        case .mobile: return "laptopcomputer"
        case .global: return "globe"
        case .power: return "battery.100"
        case .inbox: return "envelope"
        }
    }
    var title: String {
        switch self {
        case .hotel: return L("酒店办公", "Hotel Desk")
        case .mobile: return L("移动办公", "Mobile 4G")
        case .global: return L("全局回家", "Global Home")
        case .power: return L("充电宝", "Power Bank")
        case .inbox: return L("独立收信", "SMS Inbox")
        }
    }
    var detail: String {
        switch self {
        case .hotel: return L("保留 Wi-Fi 上网，只让家庭网段经 USB 回家", "Keep Mac Wi-Fi for internet; route home subnets over USB")
        case .mobile: return L("USB 提供 IPv4 默认路由，家庭网段经隧道", "Use 4G USB as default route; home subnets via WireGuard")
        case .global: return L("USB 接管 IPv4，棒子通过家庭网关访问公网", "Route all Mac traffic over USB and exit through home WireGuard")
        case .power: return L("打开热点并保留 USB 网卡，拔线后可继续管理", "Enable 2.4 GHz hotspot with USB NIC ready for standalone power")
        case .inbox: return L("关闭热点，减少采样，不改变数据开关。离线时推送需等待联网", "Hotspot off, low-power polling for SMS archival & forwarding")
        }
    }
    var plan: NetworkPlan {
        switch self {
        case .hotel: return NetworkPlan(route:"split", work:"hybrid",wg:"home",standalone:"auto")
        case .mobile: return NetworkPlan(route:"full", work:"hybrid",wg:"home",standalone:"auto")
        case .global: return NetworkPlan(route:"full", work:"hybrid",wg:"global",standalone:"auto")
        case .power: return NetworkPlan(work:"hybrid",standalone:"auto")
        case .inbox: return NetworkPlan(work:"usb_direct",standalone:"inbox")
        }
    }
}

/// Mirrors stickd's hotspot validation so a short password is refused before it is sent.
enum HotspotRules {
    static func problem(ssid: String, password: String) -> String? {
        if ssid.isEmpty || ssid.utf8.count > 32 { return L("SSID 需为 1~32 字节", "SSID must be 1–32 bytes") }
        if password.isEmpty { return nil }
        let hexDigits = CharacterSet(charactersIn: "0123456789abcdefABCDEF")
        if password.count == 64, password.unicodeScalars.allSatisfy({ hexDigits.contains($0) }) { return nil }
        guard (8...63).contains(password.count) else { return L("热点密码需为 8~63 位", "Hotspot password must be 8–63 characters") }
        guard password.unicodeScalars.allSatisfy({ (0x20...0x7e).contains($0.value) }) else {
            return L("热点密码仅支持英文字母、数字和常见符号", "Hotspot password must use printable ASCII characters only")
        }
        return nil
    }
}

/// SGP.22 activation code: LPA:1$<SM-DP+>$<MatchingID>[$<OID>[$<ConfirmationCodeRequired>]].
enum EUICCActivation {
    static func needsConfirmation(_ code: String) -> Bool {
        let parts = code.trimmingCharacters(in: .whitespaces).split(separator: "$", omittingEmptySubsequences: false)
        return parts.count == 5 && parts[4] == "1"
    }
}

/// The stick's read-only pre-departure checklist (GET /api/v1/preflight).
struct PreflightReport: Decodable, Equatable {
    struct Item: Decodable, Equatable, Identifiable {
        let id: String
        let title: String
        let status: String
        let detail: String
        let offline: Bool
    }
    let checkedAt: Int64
    let ready: Bool
    let items: [Item]

    enum CodingKeys: String, CodingKey { case checkedAt = "checked_at", ready, items }

    var verdict: String {
        let fails = items.filter { $0.status == "fail" }.count
        let warns = items.filter { $0.status == "warn" }.count
        if fails > 0 { return L("\(fails) 项需处理", "\(fails) issue(s) to fix") }
        return warns > 0 ? L("可出发 · \(warns) 项注意", "Ready · \(warns) notice(s)") : L("可出发", "Ready to Travel")
    }

    static func symbol(_ status: String) -> String {
        switch status {
        case "ok": return "checkmark.circle.fill"
        case "warn": return "exclamationmark.triangle.fill"
        case "fail": return "xmark.octagon.fill"
        default: return "questionmark.circle"
        }
    }
}

/// Checks only the Mac can make: its route to the stick, the monthly quota it
/// keeps, and its clock compared with the stick. They join the stick's own
/// preflight items in one checklist.
enum MacChecks {
    static func items(for stick: StickDevice) -> [PreflightReport.Item] {
        var items: [PreflightReport.Item] = []
        func add(_ id: String, _ title: String, _ status: String, _ detail: String) {
            items.append(.init(id: "mac." + id, title: title, status: status, detail: detail, offline: false))
        }
        let paths = stick.paths
        if stick.usbProtocol == .adbOnly {
            add("usb", L("Mac 到设备", "Mac to Stick"), "ok", L("仅 ADB 模式，Mac 不经设备上网", "ADB-only mode; Mac does not route via USB"))
        } else if paths.checked == .distantPast {
            add("usb", L("Mac 到设备", "Mac to Stick"), "unknown", L("尚未测量 Mac 路由", "Mac routes not measured yet"))
        } else if paths.usb.isEmpty {
            add("usb", L("Mac 到设备", "Mac to Stick"), "fail", L("Mac 没有经 USB 到设备的路由", "No USB route from Mac to stick"))
        } else {
            add("usb", L("Mac 到设备", "Mac to Stick"), "ok", L("USB 网卡 \(paths.usb)", "USB NIC \(paths.usb)"))
        }
        if paths.homeHijackedByTUN {
            add("route", L("Mac 默认路由", "Mac Default Route"), "warn", L("Mac 虚拟隧道（\(paths.home)）劫持了家庭目标 \(paths.target)，请在 Clash/VPN TUN 排除该网段", "Virtual tunnel (\(paths.home)) captures home target \(paths.target); exclude it in Clash/VPN TUN"))
        } else if paths.virtualRoute && stick.wgEgressMode == .globalHome && stick.wgActive {
            add("route", L("Mac 默认路由", "Mac Default Route"), "warn", L("棒子已开全局走家且 Mac 正在运行虚拟隧道（\(paths.virtualTunnelInterface)），存在双重代理；建议二选一", "Both stick Global Home and Mac TUN (\(paths.virtualTunnelInterface)) are active (double VPN); pick one"))
        } else if paths.virtualRoute {
            let tun = paths.virtualTunnelInterface
            let homeNote = paths.viaUSB ? L("，回家直走 \(paths.usb)", ", home via \(paths.usb)") : ""
            if !paths.defaultInterface.isEmpty && !paths.defaultInterface.hasPrefix("utun") {
                add("route", L("Mac 默认路由", "Mac Default Route"), "ok", L("与 Mac 虚拟隧道（\(tun)）并行，底层出口 \(paths.defaultInterface)\(homeNote)", "Coexisting with TUN (\(tun)), underlay \(paths.defaultInterface)\(homeNote)"))
            } else {
                add("route", L("Mac 默认路由", "Mac Default Route"), "ok", L("Mac 虚拟隧道 \(tun) 运行中\(homeNote)", "Mac TUN \(tun) active\(homeNote)"))
            }
        } else if paths.defaultInterface.isEmpty {
            add("route", L("Mac 默认路由", "Mac Default Route"), "unknown", L("尚未测量", "Not measured"))
        } else {
            add("route", L("Mac 默认路由", "Mac Default Route"), "ok", L("默认经 \(paths.defaultInterface)", "Default via \(paths.defaultInterface)"))
        }
        let left = stick.monthlyLimitGB - stick.monthlyUsedGB
        if stick.monthlyLimitGB <= 0 {
            add("quota", L("月流量", "Monthly Quota"), "unknown", L("未设置月配额", "Quota not configured"))
        } else if left <= 0 {
            add("quota", L("月流量", "Monthly Quota"), "warn", L(String(format: "已超出月配额 %.1f GB", -left), String(format: "Exceeded quota by %.1f GB", -left)))
        } else if left < stick.monthlyLimitGB * 0.1 {
            add("quota", L("月流量", "Monthly Quota"), "warn", L(String(format: "仅剩 %.2f GB", left), String(format: "Only %.2f GB left", left)))
        } else {
            add("quota", L("月流量", "Monthly Quota"), "ok", L(String(format: "剩余 %.1f GB / %.0f GB", left, stick.monthlyLimitGB), String(format: "%.1f GB / %.0f GB remaining", left, stick.monthlyLimitGB)))
        }
        if abs(stick.systemTimeDriftSec) > 120 {
            add("clock", L("与 Mac 对时", "Clock Sync"), "warn", L("设备时钟与 Mac 相差 \(stick.systemTimeDriftSec) 秒", "Clock drift \(stick.systemTimeDriftSec)s vs Mac"))
        } else {
            add("clock", L("与 Mac 对时", "Clock Sync"), "ok", L("相差 \(stick.systemTimeDriftSec) 秒", "Drift \(stick.systemTimeDriftSec)s"))
        }
        return items
    }

    /// The verdict over stick and Mac items together.
    static func verdict(_ items: [PreflightReport.Item]) -> (ready: Bool, text: String) {
        let fails = items.filter { $0.status == "fail" }.count
        let warns = items.filter { $0.status == "warn" }.count
        if fails > 0 { return (false, L("\(fails) 项需处理", "\(fails) issue(s) to fix")) }
        return (true, warns > 0 ? L("可出发 · \(warns) 项注意", "Ready · \(warns) notice(s)") : L("可出发", "Ready to Travel"))
    }
}
