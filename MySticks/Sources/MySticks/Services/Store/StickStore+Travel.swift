import AppKit
import Foundation
import Observation
import SwiftUI

extension StickStore {
    // MARK: - Travel and recovery

    func startPlan(_ plan: NetworkPlan, id: String) {
        guard !demoModeEnabled else { showToast(L("演示模式不会修改设备", "Demo Mode does not modify hardware")); return }
        if plan.route == "full", let device = sticks.first(where: {$0.id==id}),
           device.isRoaming || device.monthlyUsedGB >= device.monthlyLimitGB {
            showToast(L("漫游中或已达月预算，未应用全量预设", "Roaming or monthly quota reached; full-4G preset skipped"))
            return
        }
        if let ap = plan.hotspot_gateway {
            let proposed = ap.split(separator: "/").first.map(String.init) ?? ""
            if sticks.contains(where: { $0.isConnected && $0.managementIP == proposed }) {
                showToast(L("热点网段与 USB 网段冲突", "Hotspot subnet conflicts with USB subnet"))
                return
            }
        }
        if !plan.gateway.isEmpty {
            let proposed = plan.gateway.split(separator:"/").first.map(String.init) ?? ""
            if sticks.contains(where: { $0.id != id && $0.isConnected && $0.managementIP == proposed }) {
                showToast(L("网段与另一只棒冲突", "Subnet conflicts with another connected stick"))
                return
            }
        }
        if plan.route == "split" && !macWiFiAssociated { showToast(L("请先连接 Wi-Fi", "Connect Mac Wi-Fi first")); return }
        runHardwareAction(stickID: id, label: plan.action == "start" ? L("网络试用", "Network Trial") : (plan.action == "confirm" ? L("保留配置", "Confirm Config") : L("恢复原设置", "Revert Config"))) {
            try await self.httpClient.trial(plan, for:id)
            await MainActor.run { self.updateStick(id) { $0.paths.checked = .distantPast } }
        }
    }

    func checkDomain(_ domain: String) {
        let device = selectedStick
        dnsResult = L("正在检查…", "Checking…")
        Task {
            let result = await inspector.lookup(domain, networks:device.homeSubnets)
            if selectedStickID == device.id { dnsResult = result }
        }
    }

    func measurePosition(_ name: String, id: String) {
        guard !measuring, !demoModeEnabled else { return }
        measuring = true
        let gen = epoch
        Task {
            defer { measuring = false }
            var last: UInt64 = 0
            var samples: [String: PositionResult] = [:]
            for _ in 0..<32 {
                guard epoch == gen, let device = sticks.first(where: {$0.id == id && $0.isConnected}) else { return }
                if device.sequence != last && device.freshRF {
                    last = device.sequence
                    let key = "\(device.rf.band) · PCI \(device.rf.pci)"
                    var sample = samples[key] ?? PositionResult(name:name,cell:key)
                    sample.sinr.append(device.rf.sinr)
                    sample.rsrq.append(device.rf.rsrq)
                    sample.rsrp.append(device.rf.rsrp)
                    samples[key] = sample
                }
                try? await Task.sleep(for:.seconds(1))
            }
            guard epoch == gen else { return }
            appendPositions(Array(samples.values), for: id)
            if samples.isEmpty { showToast(L("未获得有效射频样本", "No valid RF samples collected")) }
        }
    }

    // MARK: - Per-Stick Persistent Preferences

    func loadPersistedStickPrefs(for id: String) {
        guard !id.isEmpty else { return }
        let d = UserDefaults.standard
        if perStickAutoFailover[id] == nil {
            perStickAutoFailover[id] = d.bool(forKey: "mysticks.autoFailover.\(id)")
        }
        if perStickAutoBudgetMB[id] == nil {
            let saved = d.integer(forKey: "mysticks.autoBudgetMB.\(id)")
            perStickAutoBudgetMB[id] = saved >= 100 ? saved : 500
        }
        if perStickTestDomain[id] == nil {
            perStickTestDomain[id] = d.string(forKey: "mysticks.testDomain.\(id)") ?? ""
        }
        if positions[id] == nil,
           let data = d.data(forKey: "mysticks.positions.\(id)"),
           let decoded = try? JSONDecoder().decode([PositionResult].self, from: data) {
            positions[id] = decoded
        }
    }

    func autoFailoverEnabled(for id: String) -> Bool {
        if let cached = perStickAutoFailover[id] { return cached }
        return UserDefaults.standard.bool(forKey: "mysticks.autoFailover.\(id)")
    }

    func setAutoFailover(_ enabled: Bool, for id: String) {
        guard !id.isEmpty else { return }
        perStickAutoFailover[id] = enabled
        guard !demoModeEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: "mysticks.autoFailover.\(id)")
    }

    func autoBudgetMB(for id: String) -> Int {
        if let cached = perStickAutoBudgetMB[id] { return cached }
        let saved = UserDefaults.standard.integer(forKey: "mysticks.autoBudgetMB.\(id)")
        return saved >= 100 ? saved : 500
    }

    func setAutoBudgetMB(_ mb: Int, for id: String) {
        guard !id.isEmpty else { return }
        let clamped = max(100, min(10000, mb))
        perStickAutoBudgetMB[id] = clamped
        guard !demoModeEnabled else { return }
        UserDefaults.standard.set(clamped, forKey: "mysticks.autoBudgetMB.\(id)")
    }

    func testDomain(for id: String) -> String {
        if let cached = perStickTestDomain[id] { return cached }
        return UserDefaults.standard.string(forKey: "mysticks.testDomain.\(id)") ?? ""
    }

    func setTestDomain(_ domain: String, for id: String) {
        guard !id.isEmpty else { return }
        perStickTestDomain[id] = domain
        guard !demoModeEnabled else { return }
        UserDefaults.standard.set(domain, forKey: "mysticks.testDomain.\(id)")
    }

    func positionsForStick(_ id: String) -> [PositionResult] {
        if let cached = positions[id] { return cached }
        if let data = UserDefaults.standard.data(forKey: "mysticks.positions.\(id)"),
           let decoded = try? JSONDecoder().decode([PositionResult].self, from: data) {
            return decoded
        }
        return []
    }

    func appendPositions(_ newItems: [PositionResult], for id: String) {
        guard !newItems.isEmpty else { return }
        var list = positionsForStick(id)
        list.append(contentsOf: newItems)
        if list.count > 20 {
            list.removeFirst(list.count - 20)
        }
        positions[id] = list
        guard !demoModeEnabled else { return }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: "mysticks.positions.\(id)")
        }
    }

    func clearPositions(for id: String) {
        positions[id] = []
        guard !demoModeEnabled else { return }
        UserDefaults.standard.removeObject(forKey: "mysticks.positions.\(id)")
    }

    func runPreflight(for id: String) {
        guard !demoModeEnabled, preflightRunning == nil else { return }
        preflightRunning = id
        Task { [weak self] in
            guard let self else { return }
            defer { self.preflightRunning = nil }
            do {
                await self.ensureHTTPChannel(for: id)
                self.preflight[id] = try await self.httpClient.fetchPreflight(for: id)
            } catch {
                self.showToast(L("自检失败：\(error.localizedDescription)", "Preflight failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }

    // MARK: - Clash / Mihomo Assisted Diagnostics & Portal Login (Opt-In, Environment-Aware)

    /// #1: Suspends Clash TUN, opens the hotel Captive Portal login trigger in the default browser,
    /// polls `en0` directly via `IFSCOPE` every 3s for up to 3 minutes, and guarantees TUN restoration.
    func startHotelPortalAssist() {
        guard !demoModeEnabled, !portalAssistState.isWaiting else { return }
        let wifiIface = macWiFiInterface.isEmpty ? "en0" : macWiFiInterface
        let canBounce = canControlClashAPI
        let clashURL = clashControllerURL
        let clashSecret = clashControllerSecret

        portalAssistTask?.cancel()
        portalAssistTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let tunSuspended = canBounce
                ? await ClashTUNCoordinator.suspendTUNBeforeSplitIfEnabled(baseURL: clashURL, secret: clashSecret)
                : false
            self.portalAssistState = .waitingForLogin(startedAt: Date(), tunSuspended: tunSuspended, wifiIface: wifiIface)
            self.assistantNote = tunSuspended
                ? L("已临时挂起 Clash TUN 并打开酒店认证页；完成登录后将自动恢复 TUN。",
                    "Clash TUN suspended and portal page opened; TUN will auto-restore once login completes.")
                : L("已打开酒店认证页，正在监测 \(wifiIface) 是否完成认证…",
                    "Opened portal login page; watching \(wifiIface) for internet access…")

            if let portalURL = URL(string: "http://captive.apple.com/hotspot-detect.html") {
                NSWorkspace.shared.open(portalURL)
            }

            var restored = false
            func ensureTUNRestored() async {
                if tunSuspended && !restored {
                    restored = true
                    await ClashTUNCoordinator.restoreTUNAfterSplit(baseURL: clashURL, secret: clashSecret)
                }
            }

            var loginPassed = false
            for _ in 0..<60 {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { break }
                let outcome = await self.inspector.probeWiFiInternet(interface: wifiIface)
                if outcome == .ok {
                    loginPassed = true
                    break
                }
            }

            await ensureTUNRestored()
            if Task.isCancelled {
                self.portalAssistState = .cancelled(restoredTUN: tunSuspended)
                self.assistantNote = tunSuspended
                    ? L("已取消酒店认证并恢复 Clash TUN。", "Portal assist cancelled; Clash TUN restored.")
                    : L("已取消酒店认证监测。", "Portal assist cancelled.")
                return
            }

            if loginPassed {
                self.macWiFiL3State = .healthy
                self.macWiFiOnline = true
                self.routes.l3StateConfirmed()
                self.portalAssistState = .succeeded(restoredTUN: tunSuspended)
                self.assistantNote = tunSuspended
                    ? L("酒店 Wi-Fi 认证已通过，已自动恢复 Clash TUN。", "Hotel Wi-Fi login succeeded; Clash TUN restored.")
                    : L("酒店 Wi-Fi 认证已通过，外网已恢复。", "Hotel Wi-Fi login succeeded; internet restored.")
                self.showToast(self.assistantNote)
                if self.smartAlertsEnabled {
                    SMSNotifier.shared.postSmartAlert(
                        id: "mysticks.portal.assist.ok",
                        title: L("酒店 Wi-Fi 认证已通过", "Hotel Wi-Fi Login Complete"),
                        body: self.assistantNote
                    )
                }
                self.routes.evaluate(in: self)
            } else {
                self.portalAssistState = .timedOut(restoredTUN: tunSuspended)
                self.assistantNote = tunSuspended
                    ? L("等待酒店认证超时（3 分钟），已自动恢复 Clash TUN。", "Portal login timed out (3m); Clash TUN restored.")
                    : L("等待酒店认证超时（3 分钟）。", "Portal login timed out (3m).")
                self.showToast(self.assistantNote)
            }
        }
    }

    func cancelHotelPortalAssist() {
        portalAssistTask?.cancel()
        portalAssistTask = nil
    }

    /// #2: Manually flushes stale public Clash connections while preserving configured home subnets & loopback.
    func flushClashZombieConnections(for id: String) {
        guard canControlClashAPI, !demoModeEnabled else { return }
        let stick = sticks.first(where: { $0.id == id })
        let preserveSubnets = (stick?.homeSubnets ?? []) + ((stick?.managementIP.isEmpty == false) ? ["\(stick!.managementIP)/32"] : [])
        let preserveDomains = stick?.homeDNSSuffixes ?? []
        let url = clashControllerURL
        let secret = clashControllerSecret
        Task { @MainActor [weak self] in
            guard let self else { return }
            let count = await ClashTUNCoordinator.flushPublicConnections(
                preserveSubnets: preserveSubnets,
                preserveDomains: preserveDomains,
                baseURL: url,
                secret: secret
            )
            self.showToast(L("已清理 \(count) 条公网僵尸连接（已保留回家内网）", "Flushed \(count) stale public connections (home LAN preserved)"))
        }
    }

    /// #4: Measures direct Wi-Fi, active Clash proxy node, and 4G home tunnel in parallel to attribute slowness.
    func runLatencyAttribution(for id: String) {
        guard !demoModeEnabled, !isRunningLatencyAttribution,
              let stick = sticks.first(where: { $0.id == id }) else { return }
        isRunningLatencyAttribution = true
        let wifiIface = macWiFiAssociated ? macWiFiInterface : ""
        let homeTarget = PathReport.homeTarget(stick.homeDNSServer, stick.homeSubnets)
        let useClash = canControlClashAPI
        let clashURL = clashControllerURL
        let clashSecret = clashControllerSecret
        let routingMode = stick.homeRoutingMode

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningLatencyAttribution = false }

            async let wifiTask: Double? = wifiIface.isEmpty ? nil : self.inspector.probeInterfaceLatencyMs(interface: wifiIface)
            async let homeTask: Double? = homeTarget.isEmpty ? nil : self.inspector.probePingMs(homeTarget)
            async let proxyTask: (ClashProxySelection?, Double?) = {
                guard useClash else { return (nil, nil) }
                let mode: String
                if case .success(let cfg) = await ClashTUNCoordinator.fetchTUNConfig(baseURL: clashURL, secret: clashSecret) {
                    mode = cfg.mode
                } else {
                    mode = "rule"
                }
                guard case .success(let sel) = await ClashTUNCoordinator.fetchActiveProxySelection(baseURL: clashURL, secret: clashSecret, mode: mode),
                      let selection = sel else {
                    return (nil, nil)
                }
                let delay = await ClashTUNCoordinator.measureProxyDelayMs(nodeName: selection.node, baseURL: clashURL, secret: clashSecret)
                return (selection, delay)
            }()

            let wifiMs = await wifiTask
            let homeMs = await homeTask
            let (proxySel, proxyMs) = await proxyTask

            self.latencyAttribution = ClashDiagnostics.attributeBottleneck(
                wifiMs: wifiMs,
                proxyMs: proxyMs,
                proxySelection: proxySel,
                homeMs: homeMs,
                routingMode: routingMode
            )
        }
    }

    /// #5: Inspects live Clash `/rules` and `/connections` to pinpoint exact rules or sessions capturing home subnets.
    func runHomeHijackAudit(for id: String) {
        guard !demoModeEnabled, !isRunningHomeHijackAudit, canControlClashAPI,
              let stick = sticks.first(where: { $0.id == id }) else { return }
        isRunningHomeHijackAudit = true
        let subnets = stick.homeSubnets
        let domains = stick.homeDNSSuffixes
        let macHijacked = stick.paths.homeHijackedByTUN
        let macTUN = stick.paths.home
        let clashURL = clashControllerURL
        let clashSecret = clashControllerSecret

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningHomeHijackAudit = false }

            async let rulesRes = ClashTUNCoordinator.fetchRules(baseURL: clashURL, secret: clashSecret)
            async let connsRes = ClashTUNCoordinator.fetchConnections(baseURL: clashURL, secret: clashSecret)
            let (rr, cr) = await (rulesRes, connsRes)

            switch (rr, cr) {
            case (.success(let rules), .success(let conns)):
                self.homeHijackReport = ClashDiagnostics.analyzeHomeHijack(
                    homeSubnets: subnets,
                    homeDomains: domains,
                    rules: rules,
                    connections: conns,
                    macTUNHijacked: macHijacked,
                    macTUNInterface: macTUN
                )
            case (.failure(let err), _), (_, .failure(let err)):
                self.showToast(err.localizedDescription)
            }
        }
    }

    func flushHijackedHomeConnections(for id: String) {
        guard canControlClashAPI, let report = homeHijackReport, !report.hijackedConnections.isEmpty else { return }
        let ids = report.hijackedConnections.map(\.id)
        let clashURL = clashControllerURL
        let clashSecret = clashControllerSecret
        Task { @MainActor [weak self] in
            guard let self else { return }
            var closed = 0
            for cid in ids {
                if await ClashTUNCoordinator.closeConnection(id: cid, baseURL: clashURL, secret: clashSecret) {
                    closed += 1
                }
            }
            self.showToast(L("已清理 \(closed) 条被劫持的回家连接", "Flushed \(closed) hijacked home connections"))
            self.runHomeHijackAudit(for: id)
        }
    }
}
