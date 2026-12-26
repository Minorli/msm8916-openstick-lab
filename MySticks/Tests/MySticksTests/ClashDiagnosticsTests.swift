import Foundation
import Testing
@testable import MySticks

@Test func clashCIDRMathAndPathEncoding() {
    #expect(ClashDiagnostics.ipv4InCIDR("172.16.0.1", cidr: "172.16.0.0/24"))
    #expect(!ClashDiagnostics.ipv4InCIDR("172.16.1.1", cidr: "172.16.0.0/24"))
    #expect(ClashDiagnostics.ipv4InCIDR("10.191.17.1", cidr: "10.191.17.1/32"))
    #expect(!ClashDiagnostics.ipv4InCIDR("invalid", cidr: "172.16.0.0/24"))

    #expect(ClashDiagnostics.cidrsOverlap("172.16.0.0/12", "172.16.0.0/24"))
    #expect(ClashDiagnostics.cidrsOverlap("172.16.0.0/24", "172.16.0.0/12"))
    #expect(!ClashDiagnostics.cidrsOverlap("192.168.1.0/24", "172.16.0.0/24"))
    #expect(ClashDiagnostics.isRFC1918CIDR("172.16.0.0/24"))
    #expect(ClashDiagnostics.isRFC1918CIDR("10.8.0.0/24"))
    #expect(!ClashDiagnostics.isRFC1918CIDR("8.8.8.0/24"))

    let encoded = ClashDiagnostics.encodePathSegment("🇭🇰 香港 01/专线?a+b#1")
    #expect(!encoded.contains("/"))
    #expect(!encoded.contains("?"))
    #expect(!encoded.contains("#"))
    #expect(!encoded.contains("+"))
    #expect(!encoded.contains(" "))
}

@Test func clashSelectiveZombieFlushPreservesHomeAndLoopback() {
    let sampleJSON = """
    {
      "connections": [
        {"id": "pub-1", "metadata": {"destinationIP": "140.82.121.4", "host": "github.com", "destinationPort": "443", "network": "tcp"}, "chains": ["HK-01", "Proxy"], "rule": "MATCH", "rulePayload": ""},
        {"id": "pub-2", "metadata": {"destinationIP": "", "remoteDestination": "223.5.5.5", "host": "www.baidu.com", "destinationPort": "443", "network": "tcp"}, "chains": ["DIRECT"], "rule": "GEOSITE", "rulePayload": "cn"},
        {"id": "home-ip", "metadata": {"destinationIP": "172.16.0.10", "host": "", "destinationPort": "22", "network": "tcp"}, "chains": ["DIRECT"], "rule": "IP-CIDR", "rulePayload": "172.16.0.0/24"},
        {"id": "home-vpn", "metadata": {"destinationIP": "10.8.0.2", "host": "", "destinationPort": "445", "network": "tcp"}, "chains": ["DIRECT"], "rule": "IP-CIDR", "rulePayload": "10.8.0.0/24"},
        {"id": "home-dom", "metadata": {"destinationIP": "", "host": "nas.lan", "destinationPort": "5000", "network": "tcp"}, "chains": ["DIRECT"], "rule": "DOMAIN-SUFFIX", "rulePayload": "lan"},
        {"id": "stick-mgmt", "metadata": {"destinationIP": "10.191.17.1", "host": "", "destinationPort": "17917", "network": "tcp"}, "chains": ["DIRECT"], "rule": "IP-CIDR", "rulePayload": "10.191.17.1/32"},
        {"id": "loopback-v4", "metadata": {"destinationIP": "127.0.0.1", "host": "localhost", "destinationPort": "9097", "network": "tcp"}, "chains": ["DIRECT"], "rule": "", "rulePayload": ""},
        {"id": "loopback-v6", "metadata": {"destinationIP": "::1", "host": "", "destinationPort": "8080", "network": "tcp"}, "chains": ["DIRECT"], "rule": "", "rulePayload": ""},
        {"id": "link-local", "metadata": {"destinationIP": "169.254.10.20", "host": "", "destinationPort": "80", "network": "tcp"}, "chains": ["DIRECT"], "rule": "", "rulePayload": ""}
      ]
    }
    """.data(using: .utf8)!

    let conns = ClashDiagnostics.parseConnectionsJSON(sampleJSON)
    #expect(conns.count == 9)
    #expect(conns[1].destinationIP == "223.5.5.5")

    let toFlush = ClashDiagnostics.selectZombieConnectionIDs(
        conns,
        preserveSubnets: ["172.16.0.0/24", "10.8.0.0/24", "10.191.17.1/32"],
        preserveDomains: ["lan"]
    )
    #expect(toFlush == ["pub-1", "pub-2"])
}

@Test func clashActiveProxyResolutionAndCycleSafety() {
    let proxies: [String: Any] = [
        "GLOBAL": ["type": "Selector", "now": "DIRECT"],
        "MainProxy": ["type": "Selector", "now": "AutoFallback"],
        "AutoFallback": ["type": "Fallback", "now": "HK-IPLC-01"],
        "HK-IPLC-01": ["type": "Vless"],
        "DIRECT": ["type": "Direct"]
    ]
    let ruleSel = ClashDiagnostics.resolveActiveProxyNode(from: proxies, mode: "rule")
    #expect(ruleSel == ClashProxySelection(group: "MainProxy", node: "HK-IPLC-01"))
    #expect(ruleSel?.displayName == "MainProxy → HK-IPLC-01")

    // Cycle safety: must terminate cleanly without infinite recursion.
    let cyclic: [String: Any] = [
        "A": ["type": "Selector", "now": "B"],
        "B": ["type": "Fallback", "now": "A"]
    ]
    #expect(ClashDiagnostics.resolveActiveProxyNode(from: cyclic, mode: "rule") == nil)
}

@Test func clashLatencyAttributionCoversAllBottlenecksAndEnglishClean() {
    let sel = ClashProxySelection(group: "Proxy", node: "HK-01")

    let healthy = ClashDiagnostics.attributeBottleneck(wifiMs: 42, proxyMs: 88, proxySelection: sel, homeMs: 75, routingMode: .splitHomeOnly)
    #expect(healthy.bottleneck == .allHealthy)

    let badWiFi = ClashDiagnostics.attributeBottleneck(wifiMs: nil, proxyMs: 110, proxySelection: sel, homeMs: 75, routingMode: .splitHomeOnly)
    #expect(badWiFi.bottleneck == .wifiSlowOrDown)

    let badProxy = ClashDiagnostics.attributeBottleneck(wifiMs: 38, proxyMs: 780, proxySelection: sel, homeMs: 80, routingMode: .splitHomeOnly)
    #expect(badProxy.bottleneck == .proxySlowOrDown)

    let badHome = ClashDiagnostics.attributeBottleneck(wifiMs: 40, proxyMs: 95, proxySelection: sel, homeMs: 520, routingMode: .splitHomeOnly)
    #expect(badHome.bottleneck == .cellularOrHomeSlow)

    let bothBad = ClashDiagnostics.attributeBottleneck(wifiMs: 650, proxyMs: nil, proxySelection: sel, homeMs: 70, routingMode: .splitHomeOnly)
    #expect(bothBad.bottleneck == .bothExternalSlow)

    let full4GBadProxy = ClashDiagnostics.attributeBottleneck(wifiMs: nil, proxyMs: nil, proxySelection: sel, homeMs: 82, routingMode: .full4GAndHome)
    #expect(full4GBadProxy.bottleneck == .proxySlowOrDown)

    // Verify English strings have no CJK characters.
    func hasCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
    L10n.$overrideLanguage.withValue(.en) {
        for r in [
            ClashDiagnostics.attributeBottleneck(wifiMs: 42, proxyMs: 88, proxySelection: sel, homeMs: 75, routingMode: .splitHomeOnly),
            ClashDiagnostics.attributeBottleneck(wifiMs: nil, proxyMs: 110, proxySelection: sel, homeMs: 75, routingMode: .splitHomeOnly),
            ClashDiagnostics.attributeBottleneck(wifiMs: 38, proxyMs: 780, proxySelection: sel, homeMs: 80, routingMode: .splitHomeOnly),
            ClashDiagnostics.attributeBottleneck(wifiMs: 40, proxyMs: 95, proxySelection: sel, homeMs: 520, routingMode: .splitHomeOnly),
            ClashDiagnostics.attributeBottleneck(wifiMs: 650, proxyMs: nil, proxySelection: sel, homeMs: 70, routingMode: .splitHomeOnly),
            ClashDiagnostics.attributeBottleneck(wifiMs: nil, proxyMs: nil, proxySelection: sel, homeMs: 82, routingMode: .full4GAndHome)
        ] {
            #expect(!hasCJK(r.bottleneck.title))
            #expect(!hasCJK(r.summary))
            #expect(!hasCJK(r.advice))
        }
    }

    // Verify macOS ping average parser.
    let pingOut = """
    PING 172.16.0.1 (172.16.0.1): 56 data bytes
    64 bytes from 172.16.0.1: icmp_seq=0 ttl=63 time=65.554 ms
    --- 172.16.0.1 ping statistics ---
    2 packets transmitted, 2 packets received, 0.0% packet loss
    round-trip min/avg/max/stddev = 65.554/71.438/82.487/7.819 ms
    """
    #expect(PathInspector.parsePingAverageMs(pingOut) == 71.438)
}

@Test func clashHomeHijackAuditPinpointsRulesAndConnections() {
    // 1. Clean ruleset: Mihomo v1.19+ uses mixed-case `IPCIDR`, `GeoIP`, `Match` without hyphens.
    let cleanRulesJSON = """
    {
      "rules": [
        {"index": 7, "type": "IPCIDR", "payload": "10.0.0.0/8", "proxy": "DIRECT"},
        {"index": 11, "type": "IPCIDR", "payload": "172.16.0.0/12", "proxy": "DIRECT"},
        {"index": 236, "type": "Match", "payload": "", "proxy": "Proxy"}
      ]
    }
    """.data(using: .utf8)!
    let cleanRules = ClashDiagnostics.parseRulesJSON(cleanRulesJSON)
    let cleanReport = ClashDiagnostics.analyzeHomeHijack(
        homeSubnets: ["172.16.0.0/24", "10.8.0.0/24"],
        homeDomains: ["lan"],
        rules: cleanRules,
        connections: [],
        macTUNHijacked: false,
        macTUNInterface: ""
    )
    #expect(!cleanReport.hasIssue)
    #expect(cleanReport.ruleMatches.count == 2)
    #expect(cleanReport.ruleMatches[0].rule.index == 11)
    #expect(cleanReport.ruleMatches[1].rule.index == 7)
    #expect(cleanReport.offendingRules.isEmpty)
    #expect(ClashDiagnostics.ruleMatchesSubnet(ClashRule(index: 0, type: "GeoIP", payload: "LAN", proxy: "DIRECT"), subnet: "172.16.0.0/24"))
    #expect(!ClashDiagnostics.ruleMatchesSubnet(ClashRule(index: 0, type: "GeoIP", payload: "LAN", proxy: "DIRECT"), subnet: "8.8.8.0/24"))

    // 2. Offending ruleset: broad IP-CIDR overlaps 172.16.0.0/24 and MATCH catches 10.8.0.0/24.
    let badRules = [
        ClashRule(index: 10, type: "IP-CIDR", payload: "172.16.0.0/12", proxy: "Proxy"),
        ClashRule(index: 99, type: "MATCH", payload: "", proxy: "Proxy")
    ]
    let conns = [
        ClashConnection(id: "c1", destinationIP: "172.16.0.50", host: "nas.lan", destinationPort: "443", network: "tcp", chains: ["HK-01", "Proxy"], rule: "IP-CIDR", rulePayload: "172.16.0.0/12"),
        ClashConnection(id: "c2", destinationIP: "172.16.0.1", host: "", destinationPort: "80", network: "tcp", chains: ["DIRECT"], rule: "IP-CIDR", rulePayload: "172.16.0.0/24"),
        ClashConnection(id: "c3", destinationIP: "1.1.1.1", host: "", destinationPort: "443", network: "tcp", chains: ["HK-01", "Proxy"], rule: "MATCH", rulePayload: "")
    ]
    let badReport = ClashDiagnostics.analyzeHomeHijack(
        homeSubnets: ["172.16.0.0/24", "10.8.0.0/24"],
        homeDomains: ["lan"],
        rules: badRules,
        connections: conns,
        macTUNHijacked: false,
        macTUNInterface: ""
    )
    #expect(badReport.hasIssue)
    #expect(badReport.offendingRules.count == 2)
    #expect(badReport.offendingRules[0].rule.index == 10)
    #expect(badReport.offendingRules[1].rule.index == 99)
    #expect(badReport.hijackedConnections.map(\.id) == ["c1"])
    #expect(badReport.suggestedConfigSnippet.contains("route-exclude-address:"))
    #expect(badReport.suggestedConfigSnippet.contains("IP-CIDR,172.16.0.0/24,DIRECT,no-resolve"))
    #expect(badReport.suggestedConfigSnippet.contains("DOMAIN-SUFFIX,lan,DIRECT"))

    // 3. PortalAssistState transitions.
    #expect(!PortalAssistState.idle.isWaiting)
    #expect(PortalAssistState.waitingForLogin(startedAt: Date(), tunSuspended: true, wifiIface: "en0").isWaiting)
    #expect(!PortalAssistState.succeeded(restoredTUN: true).isWaiting)
    #expect(!PortalAssistState.cancelled(restoredTUN: true).isWaiting)
}
