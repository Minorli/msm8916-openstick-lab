import Foundation

// MARK: - Clash API Models & Pure Diagnostic Algorithms

struct ClashConnection: Identifiable, Equatable, Sendable {
    let id: String
    let destinationIP: String
    let host: String
    let destinationPort: String
    let network: String
    let chains: [String]
    let rule: String
    let rulePayload: String

    var isDirect: Bool {
        chains.contains { $0.caseInsensitiveCompare("DIRECT") == .orderedSame }
    }

    var displayTarget: String {
        let addr = host.isEmpty ? destinationIP : host
        if addr.isEmpty { return id }
        return destinationPort.isEmpty ? addr : "\(addr):\(destinationPort)"
    }
}

struct ClashRule: Equatable, Sendable {
    let index: Int
    let type: String
    let payload: String
    let proxy: String

    var isDirect: Bool {
        proxy.caseInsensitiveCompare("DIRECT") == .orderedSame
    }

    var displayText: String {
        let p = payload.isEmpty ? "" : ",\(payload)"
        return "#\(index) \(type)\(p) → \(proxy)"
    }
}

struct ClashProxySelection: Equatable, Sendable {
    let group: String
    let node: String

    var displayName: String {
        group == node ? node : "\(group) → \(node)"
    }
}

enum LatencyBottleneck: String, Equatable, Sendable {
    case allHealthy
    case wifiSlowOrDown
    case proxySlowOrDown
    case cellularOrHomeSlow
    case bothExternalSlow

    var title: String {
        switch self {
        case .allHealthy:
            return L("各段链路均健康", "All Link Legs Healthy")
        case .wifiSlowOrDown:
            return L("瓶颈在酒店 / 本地 Wi-Fi", "Bottleneck: Hotel / Local Wi-Fi")
        case .proxySlowOrDown:
            return L("瓶颈在 Clash 代理节点", "Bottleneck: Clash Proxy Node")
        case .cellularOrHomeSlow:
            return L("瓶颈在 4G 蜂窝 / 回家隧道", "Bottleneck: 4G Cellular / Home Tunnel")
        case .bothExternalSlow:
            return L("当前公网底层与代理均较慢", "Both Underlying Wi-Fi & Proxy Are Slow")
        }
    }

    var symbol: String {
        switch self {
        case .allHealthy: return "checkmark.seal.fill"
        case .wifiSlowOrDown: return "wifi.exclamationmark"
        case .proxySlowOrDown: return "network.badge.shield.half.filled"
        case .cellularOrHomeSlow: return "antenna.radiowaves.left.and.right.slash"
        case .bothExternalSlow: return "exclamationmark.triangle.fill"
        }
    }
}

struct LatencyAttributionReport: Equatable, Sendable {
    let checkedAt: Date
    let wifiDirectMs: Double?
    let proxyDelayMs: Double?
    let proxySelection: ClashProxySelection?
    let homeTunnelMs: Double?
    let bottleneck: LatencyBottleneck
    let summary: String
    let advice: String
}

struct HomeHijackRuleMatch: Identifiable, Equatable, Sendable {
    var id: String { "\(subnet)-\(rule.index)" }
    let subnet: String
    let rule: ClashRule
    let isOffending: Bool
}

struct HomeHijackReport: Equatable, Sendable {
    let checkedAt: Date
    let macTUNHijacked: Bool
    let macTUNInterface: String
    let ruleMatches: [HomeHijackRuleMatch]
    let hijackedConnections: [ClashConnection]
    let suggestedConfigSnippet: String

    var offendingRules: [HomeHijackRuleMatch] {
        ruleMatches.filter(\.isOffending)
    }

    var hasIssue: Bool {
        macTUNHijacked || !offendingRules.isEmpty || !hijackedConnections.isEmpty
    }
}

enum PortalAssistState: Equatable, Sendable {
    case idle
    case waitingForLogin(startedAt: Date, tunSuspended: Bool, wifiIface: String)
    case succeeded(restoredTUN: Bool)
    case cancelled(restoredTUN: Bool)
    case timedOut(restoredTUN: Bool)

    var isWaiting: Bool {
        if case .waitingForLogin = self { return true }
        return false
    }
}

enum ClashDiagnostics {
    private static let builtInSpecialProxies: Set<String> = [
        "DIRECT", "REJECT", "REJECT-DROP", "PASS", "COMPATIBLE"
    ]
    private static let groupTypes: Set<String> = [
        "Selector", "URLTest", "Fallback", "LoadBalance"
    ]
    private static let rfc1918CIDRs = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]

    // MARK: - Strict URL Path Segment Encoding

    static func encodePathSegment(_ raw: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%+")
        return raw.addingPercentEncoding(withAllowedCharacters: allowed) ?? raw
    }

    // MARK: - IPv4 CIDR Math

    private static func parseIPv4(_ ip: String) -> UInt32? {
        let parts = ip.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard let byte = UInt8(part) else { return nil }
            value = (value << 8) | UInt32(byte)
        }
        return value
    }

    private static func parseCIDR(_ cidr: String) -> (network: UInt32, mask: UInt32, prefix: Int)? {
        let parts = cidr.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/")
        guard parts.count == 2,
              let ip = parseIPv4(String(parts[0])),
              let prefix = Int(parts[1]),
              (0...32).contains(prefix) else { return nil }
        let mask: UInt32 = prefix == 0 ? 0 : (UInt32.max << (32 - prefix))
        return (ip & mask, mask, prefix)
    }

    static func ipv4InCIDR(_ ip: String, cidr: String) -> Bool {
        guard let addr = parseIPv4(ip), let parsed = parseCIDR(cidr) else { return false }
        return (addr & parsed.mask) == parsed.network
    }

    static func cidrsOverlap(_ a: String, _ b: String) -> Bool {
        guard let pa = parseCIDR(a), let pb = parseCIDR(b) else { return false }
        let commonMask = pa.prefix <= pb.prefix ? pa.mask : pb.mask
        return (pa.network & commonMask) == (pb.network & commonMask)
    }

    static func isRFC1918CIDR(_ cidr: String) -> Bool {
        rfc1918CIDRs.contains { cidrsOverlap(cidr, $0) }
    }

    // MARK: - #2 Selective Zombie Connection Filter

    /// Selects public/external Clash connection IDs to flush after a route switch,
    /// while strictly preserving loopback, link-local, and configured home-subnet connections.
    static func selectZombieConnectionIDs(
        _ connections: [ClashConnection],
        preserveSubnets: [String],
        preserveDomains: [String] = []
    ) -> [String] {
        let protectedCIDRs = ["127.0.0.0/8", "169.254.0.0/16"] + preserveSubnets.filter { !$0.isEmpty }
        let normalizedDomains = preserveDomains
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() }
            .filter { !$0.isEmpty }

        return connections.compactMap { conn in
            let ip = conn.destinationIP.trimmingCharacters(in: .whitespacesAndNewlines)
            if ip == "::1" || ip.lowercased().hasPrefix("fe80:") {
                return nil
            }
            if !ip.isEmpty && protectedCIDRs.contains(where: { ipv4InCIDR(ip, cidr: $0) }) {
                return nil
            }
            let host = conn.host.lowercased()
            if host == "localhost" || host.hasSuffix(".local") {
                return nil
            }
            if !host.isEmpty && normalizedDomains.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
                return nil
            }
            return conn.id
        }
    }

    // MARK: - #4 Active Proxy Resolution & Latency Attribution

    /// Walks Clash `/proxies` dictionary to find the primary user-selected group and its resolved leaf proxy node.
    static func resolveActiveProxyNode(from proxies: [String: Any], mode: String) -> ClashProxySelection? {
        func entry(_ name: String) -> [String: Any]? { proxies[name] as? [String: Any] }
        func typeOf(_ dict: [String: Any]) -> String { (dict["type"] as? String) ?? "" }
        func nowOf(_ dict: [String: Any]) -> String { (dict["now"] as? String) ?? "" }

        func followChain(startingAt groupName: String) -> String? {
            var current = groupName
            var visited = Set<String>()
            for _ in 0..<8 {
                guard !visited.contains(current), let dict = entry(current) else { return nil }
                visited.insert(current)
                let t = typeOf(dict)
                if groupTypes.contains(t) {
                    let next = nowOf(dict)
                    guard !next.isEmpty else { return nil }
                    if builtInSpecialProxies.contains(next.uppercased()) { return nil }
                    current = next
                } else {
                    return builtInSpecialProxies.contains(current.uppercased()) ? nil : current
                }
            }
            return nil
        }

        if mode.lowercased() == "global", let leaf = followChain(startingAt: "GLOBAL") {
            return ClashProxySelection(group: "GLOBAL", node: leaf)
        }

        // Prefer explicit non-GLOBAL Selector groups first (sorted for deterministic selection).
        let selectorNames = proxies.keys.sorted().filter { name in
            name != "GLOBAL" && (entry(name).map { typeOf($0) == "Selector" } ?? false)
        }
        for name in selectorNames {
            if let leaf = followChain(startingAt: name) {
                return ClashProxySelection(group: name, node: leaf)
            }
        }
        // Fallback to any non-GLOBAL URLTest/Fallback/LoadBalance group, then GLOBAL.
        let otherGroupNames = proxies.keys.sorted().filter { name in
            name != "GLOBAL" && (entry(name).map { groupTypes.contains(typeOf($0)) } ?? false)
        }
        for name in otherGroupNames {
            if let leaf = followChain(startingAt: name) {
                return ClashProxySelection(group: name, node: leaf)
            }
        }
        if let leaf = followChain(startingAt: "GLOBAL") {
            return ClashProxySelection(group: "GLOBAL", node: leaf)
        }
        return nil
    }

    static func attributeBottleneck(
        wifiMs: Double?,
        proxyMs: Double?,
        proxySelection: ClashProxySelection?,
        homeMs: Double?,
        routingMode: HomeRoutingMode,
        now: Date = Date()
    ) -> LatencyAttributionReport {
        let wifiBad = (wifiMs == nil) || (wifiMs! >= 350)
        let wifiGood = (wifiMs != nil) && (wifiMs! < 220)
        let proxyMeasured = proxySelection != nil
        let proxyBad = proxyMeasured && (
            proxyMs == nil ||
            proxyMs! >= 600 ||
            (wifiGood && proxyMs! >= 420 && proxyMs! > (wifiMs! * 3.5))
        )
        let homeBad = (homeMs == nil) || (homeMs! >= 350)

        let bottleneck: LatencyBottleneck
        let summary: String
        let advice: String

        if routingMode == .splitHomeOnly {
            if wifiBad && proxyBad {
                bottleneck = .bothExternalSlow
                summary = L("酒店 Wi-Fi 物理直连异常或高延迟，同时 Clash 代理节点响应缓慢。",
                            "Both direct hotel Wi-Fi and the Clash proxy node are slow or timing out.")
                advice = L("底层 Wi-Fi 本身不稳定，建议切换至「4G 全部流量」或重连 5 GHz / 稳定频段。",
                           "Underlying Wi-Fi is unstable; switch to Full 4G or reconnect to a cleaner Wi-Fi band.")
            } else if wifiBad {
                bottleneck = .wifiSlowOrDown
                summary = L("物理 Wi-Fi 直连延迟过高或超时（\(wifiMs.map { "\(Int($0)) ms" } ?? "超时")）。",
                            "Direct physical Wi-Fi is slow or unreachable (\(wifiMs.map { "\(Int($0)) ms" } ?? "timeout")).")
                advice = L("问题出在酒店/本地 Wi-Fi，可切至「4G 全部流量」获得更稳体验。",
                           "Bottleneck is hotel/local Wi-Fi; switch to Full 4G for a cleaner path.")
            } else if proxyBad {
                bottleneck = .proxySlowOrDown
                let nodeLabel = proxySelection?.displayName ?? "Clash"
                summary = L("酒店 Wi-Fi 直连很快（\(Int(wifiMs ?? 0)) ms），但 Clash 代理节点（\(nodeLabel)）\(proxyMs.map { "高达 \(Int($0)) ms" } ?? "测速超时")。",
                            "Direct Wi-Fi is fast (\(Int(wifiMs ?? 0)) ms), but Clash proxy (\(nodeLabel)) is \(proxyMs.map { "\(Int($0)) ms" } ?? "timing out").")
                advice = L("问题在当前代理节点而非酒店网络，请在 Clash Verge 切换更快的节点。",
                           "Bottleneck is the proxy node, not hotel Wi-Fi; switch to a faster node in Clash Verge.")
            } else if homeBad {
                bottleneck = .cellularOrHomeSlow
                summary = L("公网 Wi-Fi 与代理均正常，但 4G 回家隧道\(homeMs.map { "延迟偏高（\(Int($0)) ms）" } ?? "未响应")。",
                            "Internet Wi-Fi & proxy are healthy, but 4G home tunnel is \(homeMs.map { "slow (\(Int($0)) ms)" } ?? "unreachable").")
                advice = L("请检查棒子 4G 摆位信号（SINR/RSRP）或家庭 WireGuard 端状态。",
                           "Check stick 4G placement (SINR/RSRP) or home WireGuard endpoint health.")
            } else {
                bottleneck = .allHealthy
                summary = L("酒店 Wi-Fi、Clash 代理与 4G 回家隧道三段延迟均处于健康区间。",
                            "Hotel Wi-Fi, Clash proxy, and 4G home tunnel latencies are all healthy.")
                advice = L("当前分流链路状态极佳，无需调整。", "All three legs look crisp; no changes needed.")
            }
        } else {
            // Full 4G mode: traffic rides over 4G cellular (en8)
            if proxyBad && !homeBad {
                bottleneck = .proxySlowOrDown
                let nodeLabel = proxySelection?.displayName ?? "Clash"
                summary = L("4G 链路本身正常（回家 \(Int(homeMs ?? 0)) ms），但 Clash 代理节点（\(nodeLabel)）\(proxyMs.map { "高达 \(Int($0)) ms" } ?? "超时")。",
                            "4G link is healthy (home \(Int(homeMs ?? 0)) ms), but Clash proxy (\(nodeLabel)) is \(proxyMs.map { "\(Int($0)) ms" } ?? "timing out").")
                advice = L("问题在代理节点而非 4G 棒子，请在 Clash Verge 更换节点。",
                           "Bottleneck is the proxy node rather than 4G; pick a faster node in Clash Verge.")
            } else if homeBad {
                bottleneck = .cellularOrHomeSlow
                summary = L("当前处于全量 4G 模式，棒子蜂窝/回家链路\(homeMs.map { "延迟偏高（\(Int($0)) ms）" } ?? "未响应")。",
                            "In Full 4G mode, cellular/home tunnel is \(homeMs.map { "slow (\(Int($0)) ms)" } ?? "unreachable").")
                advice = L("请将棒子移近窗边改善 LTE 信号，或检查酒店 Wi-Fi 是否恢复。",
                           "Move the stick closer to a window for stronger LTE, or check if Wi-Fi is back.")
            } else {
                bottleneck = .allHealthy
                summary = L("全量 4G 链路与 Clash 代理均响应良好。", "Full 4G link and Clash proxy are both healthy.")
                advice = L("当前 4G 全量模式稳定运行。", "Full 4G mode is running smoothly.")
            }
        }

        return LatencyAttributionReport(
            checkedAt: now,
            wifiDirectMs: wifiMs,
            proxyDelayMs: proxyMs,
            proxySelection: proxySelection,
            homeTunnelMs: homeMs,
            bottleneck: bottleneck,
            summary: summary,
            advice: advice
        )
    }

    // MARK: - #5 Precision Home-Subnet Hijack Attribution

    static func ruleMatchesSubnet(_ rule: ClashRule, subnet: String) -> Bool {
        let t = rule.type.uppercased().replacingOccurrences(of: "-", with: "")
        let p = rule.payload.trimmingCharacters(in: .whitespacesAndNewlines)
        switch t {
        case "IPCIDR", "DSTIPCIDR":
            return cidrsOverlap(p, subnet)
        case "GEOIP":
            let up = p.uppercased()
            return (up == "LAN" || up == "PRIVATE") && isRFC1918CIDR(subnet)
        case "MATCH":
            return true
        default:
            return false
        }
    }

    static func analyzeHomeHijack(
        homeSubnets: [String],
        homeDomains: [String],
        rules: [ClashRule],
        connections: [ClashConnection],
        macTUNHijacked: Bool,
        macTUNInterface: String,
        now: Date = Date()
    ) -> HomeHijackReport {
        let cleanedSubnets = homeSubnets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains("/") && $0 != "0.0.0.0/0" }
        let cleanedDomains = homeDomains
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).lowercased() }
            .filter { !$0.isEmpty }

        // 1. Walk Clash rules top-down to find the FIRST rule matching each configured home subnet.
        var matches: [HomeHijackRuleMatch] = []
        for subnet in cleanedSubnets {
            if let first = rules.first(where: { ruleMatchesSubnet($0, subnet: subnet) }) {
                matches.append(HomeHijackRuleMatch(subnet: subnet, rule: first, isOffending: !first.isDirect))
            }
        }

        // 2. Find live Clash connections targeting configured home subnets/domains that went non-DIRECT (or entered TUN).
        let hijackedConns = connections.filter { conn in
            let ipHit = !conn.destinationIP.isEmpty && cleanedSubnets.contains(where: { ipv4InCIDR(conn.destinationIP, cidr: $0) })
            let host = conn.host.lowercased()
            let domainHit = !host.isEmpty && cleanedDomains.contains(where: { host == $0 || host.hasSuffix(".\($0)") })
            guard ipHit || domainHit else { return false }
            return !conn.isDirect || macTUNHijacked
        }

        // 3. Build copyable Clash Verge Merge/override snippet to permanently exclude home subnets.
        var snippetLines: [String] = ["tun:", "  route-exclude-address:"]
        for s in cleanedSubnets {
            snippetLines.append("    - \(s)")
        }
        snippetLines.append("prepend-rules:")
        for s in cleanedSubnets {
            snippetLines.append("  - IP-CIDR,\(s),DIRECT,no-resolve")
        }
        for d in cleanedDomains {
            snippetLines.append("  - DOMAIN-SUFFIX,\(d),DIRECT")
        }

        return HomeHijackReport(
            checkedAt: now,
            macTUNHijacked: macTUNHijacked,
            macTUNInterface: macTUNInterface,
            ruleMatches: matches,
            hijackedConnections: hijackedConns,
            suggestedConfigSnippet: snippetLines.joined(separator: "\n")
        )
    }

    // MARK: - JSON Parsers for Mihomo / Clash REST Responses

    static func parseConnectionsJSON(_ data: Data) -> [ClashConnection] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["connections"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            let meta = (item["metadata"] as? [String: Any]) ?? [:]
            let destIP = (meta["destinationIP"] as? String) ?? ""
            let fallbackIP = (meta["remoteDestination"] as? String) ?? ""
            let ip = destIP.isEmpty ? fallbackIP : destIP
            let host = (meta["host"] as? String) ?? ""
            let port = (meta["destinationPort"] as? String) ?? ""
            let net = (meta["network"] as? String) ?? ""
            let chains = (item["chains"] as? [String]) ?? []
            let rule = (item["rule"] as? String) ?? ""
            let payload = (item["rulePayload"] as? String) ?? ""
            return ClashConnection(
                id: id,
                destinationIP: ip,
                host: host,
                destinationPort: port,
                network: net,
                chains: chains,
                rule: rule,
                rulePayload: payload
            )
        }
    }

    static func parseRulesJSON(_ data: Data) -> [ClashRule] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["rules"] as? [[String: Any]] else {
            return []
        }
        return list.enumerated().compactMap { offset, item in
            guard let type = item["type"] as? String, !type.isEmpty else { return nil }
            let idx = (item["index"] as? Int) ?? offset
            let payload = (item["payload"] as? String) ?? ""
            let proxy = (item["proxy"] as? String) ?? ""
            return ClashRule(index: idx, type: type, payload: payload, proxy: proxy)
        }
    }
}
