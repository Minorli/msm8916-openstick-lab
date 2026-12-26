import Foundation

/// Serializes automatic 4G fallback decisions on the same actor as the device inventory.
/// A manual trial takes precedence over route automation.
@MainActor
final class RouteCoordinator {
    private var linkChange = Date()
    private var lastRouteChange = Date.distantPast
    private var tunRestoreBackoffUntil = Date.distantPast
    private var autoRouteOwner: String?
    private var autoStartMB: Double = 0
    private(set) var isSleeping = false

    var ownsAutoFailover: Bool { autoRouteOwner != nil }

    func clearTUNRestoreBackoff() { tunRestoreBackoffUntil = .distantPast }

    func linkChanged() { linkChange = Date() }

    /// Called when debounced L3 Wi-Fi probing already confirmed an outage or recovery (no extra 7s link-flap wait needed).
    func l3StateConfirmed() {
        linkChange = Date().addingTimeInterval(-10)
    }

    func willSleep() {
        isSleeping = true
    }

    func didWake() {
        isSleeping = false
        // Give Wi-Fi ~15s to re-associate after wake before considering auto-failover.
        linkChange = Date().addingTimeInterval(8)
    }

    func reset() {
        autoRouteOwner = nil
        lastRouteChange = .distantPast
        tunRestoreBackoffUntil = .distantPast
        autoStartMB = 0
        isSleeping = false
        linkChanged()
    }

    /// Evaluates whether a route transition succeeded based on live macOS path & DHCP lease measurements.
    nonisolated static func routeMatches(_ report: PathReport, full: Bool, requirePhysicalDefault: Bool) -> Bool {
        guard report.viaUSB else { return false }
        if full {
            if requirePhysicalDefault {
                return report.virtualRoute
                    ? report.physicalDefaultIsUSB
                    : (report.physicalDefaultIsUSB && report.internet == report.usb)
            }
            return report.physicalDefaultIsUSB || report.usbHasDefaultLease
        } else {
            return !report.physicalDefaultIsUSB && !report.usbHasDefaultLease
        }
    }

    func evaluate(in store: StickStore) {
        guard !isSleeping, !store.demoModeEnabled, !store.isBusyAction,
              Date().timeIntervalSince(linkChange) > 7,
              Date().timeIntervalSince(lastRouteChange) > 25,
              store.sticks.allSatisfy({ !$0.isConnected || $0.trialUntil == 0 }) else { return }
        if let device = store.activeConnectedStick,
           (device.paths.defaultInterface.hasPrefix("utun") || device.paths.homeHijackedByTUN),
           autoRouteOwner == nil && store.autoFailoverEnabled(for: device.id) {
            store.assistantNote = device.paths.homeHijackedByTUN
                ? L("Mac 虚拟隧道劫持了家庭网段，暂停自动接管", "Mac TUN captures home subnet; auto-failover paused")
                : L("检测到全局虚拟隧道接管默认路由，暂停自动接管", "Global Mac TUN owns default route; auto-failover paused")
            return
        }
        evaluateSingle(in: store)
    }

    /// Formats a clear, reason+action macOS notification for automatic failover and auto-recovery events.
    nonisolated static func transitionAlert(
        stickLabel: String,
        full: Bool,
        wifiState: WiFiL3State,
        wifiInterface: String,
        restoreReason: String? = nil
    ) -> (title: String, body: String) {
        let iface = wifiInterface.isEmpty ? "Wi-Fi" : "Wi-Fi (\(wifiInterface))"
        if full {
            let cause: String
            switch wifiState {
            case .captivePortal:
                cause = L("\(iface) 被网页认证拦截（Captive Portal）", "\(iface) is blocked by a Captive Portal")
            case .noInternet:
                cause = L("\(iface) 已连接但外网不可达（假死）", "\(iface) is associated but has no internet")
            case .disconnected, .healthy:
                cause = L("Mac Wi-Fi 已断开", "Mac Wi-Fi disconnected")
            }
            return (
                title: L("已自动接管 4G · \(stickLabel)", "Auto-Failover to 4G · \(stickLabel)"),
                body: L("原因：\(cause)。动作：已无缝切换为 4G 全部流量，待 Wi-Fi 恢复外网后将自动切回「仅内网分流」。",
                        "Cause: \(cause). Action: switched to Full 4G; will auto-restore Split when Wi-Fi recovers.")
            )
        } else {
            let cause = restoreReason ?? L("\(iface) 外网连通性已恢复", "\(iface) internet reachability restored")
            return (
                title: L("已自动恢复分流 · \(stickLabel)", "Split Routing Restored · \(stickLabel)"),
                body: L("原因：\(cause)。动作：已自动切回「仅内网分流」，公网恢复走 Wi-Fi，家庭网段继续经棒子回家。",
                        "Cause: \(cause). Action: restored Split (Home Only); internet is back on Wi-Fi.")
            )
        }
    }

    /// Formats a clear macOS notification when Clash/VPN TUN remains bound to the USB NIC
    /// after Full 4G -> Split (upstream mihomo Darwin monitor bug #3510) and MySticks rolls back to keep Mac online.
    nonisolated static func tunBlackholeAlert(stickLabel: String) -> (title: String, body: String) {
        (
            title: L("分流被 Clash/VPN TUN 拦截 · \(stickLabel)", "Split Blocked by Clash/VPN TUN · \(stickLabel)"),
            body: L("原因：Wi-Fi 已通，但本机 Clash/VPN TUN 仍锁死在 USB 网卡（mihomo macOS 已知缺陷）。动作：已自动回滚到 4G 保网；请先在 Clash Verge 关/开一次 TUN 模式后再切回「仅内网分流」。",
                    "Cause: Wi-Fi is online, but Clash/VPN TUN stayed bound to the USB NIC (known mihomo macOS issue). Action: rolled back to Full 4G to stay online; toggle TUN off/on in Clash Verge, then retry Split.")
        )
    }

    private func evaluateSingle(in store: StickStore) {
        guard let device = store.activeConnectedStick, device.isLiveHardware else { return }
        if let owner = autoRouteOwner, let current = store.sticks.first(where: { $0.id == owner && $0.isConnected }) {
            if current.homeRoutingMode != .full4GAndHome { autoRouteOwner = nil; return }
            let over = current.monthlyUsedGB * 1024 - autoStartMB >= Double(store.autoBudgetMB(for: current.id))
            let enabled = store.autoFailoverEnabled(for: current.id)
            if store.macWiFiOnline || !enabled || over || current.isRoaming || !current.trafficWarning.isEmpty {
                if store.macWiFiOnline && enabled && !over && !current.isRoaming && current.trafficWarning.isEmpty && Date() < tunRestoreBackoffUntil {
                    return
                }
                var restoreReason: String?
                if over || current.isRoaming || !current.trafficWarning.isEmpty {
                    store.setAutoFailover(false, for: current.id)
                    let reason = over
                        ? L("已达自动接管流量预算上限", "Auto-failover traffic budget reached")
                        : (current.isRoaming ? L("已进入数据漫游保护", "Data roaming protection triggered") : current.trafficWarning)
                    restoreReason = reason
                    store.assistantNote = L("已自动暂停断网接管：\(reason)", "Auto-failover paused: \(reason)")
                } else if !enabled {
                    restoreReason = L("已手动关闭断网自动接管", "Auto-failover was turned off")
                }
                verifyAutomaticRoute(current, full: false, restoreReason: restoreReason, in: store)
            }
            return
        }
        guard store.autoFailoverEnabled(for: device.id) && !store.macWiFiOnline && device.homeRoutingMode == .splitHomeOnly,
              device.dataAllowed && device.dataEnabled && device.registrationState.lowercased() == "home",
              !device.simKey.isEmpty && device.trafficWarning.isEmpty && !device.homeSubnets.isEmpty,
              device.cellularReachable == true && device.monthlyUsedGB < device.monthlyLimitGB else { return }
        verifyAutomaticRoute(device, full: true, restoreReason: nil, in: store)
    }

    private func verifyAutomaticRoute(_ device: StickDevice, full: Bool, restoreReason: String?, in store: StickStore) {
        lastRouteChange = Date()
        let id = device.id
        let target = PathReport.homeTarget(device.homeDNSServer, device.homeSubnets)
        let wifiIface = store.macWiFiInterface
        let wifiState = store.macWiFiL3State
        let wifiL3Degraded = store.macWiFiAssociated && !store.macWiFiOnline
        let shouldBounceClashTUN = !full && store.clashTUNSyncEnabled && (store.clashEnv.detected || device.paths.virtualRoute)
        let shouldFlushZombies = store.clashTUNSyncEnabled && store.clashAutoFlushConnections && (store.clashEnv.detected || device.paths.virtualRoute)
        let preserveSubnets = device.homeSubnets + (device.managementIP.isEmpty ? [] : ["\(device.managementIP)/32"])
        let preserveDomains = device.homeDNSSuffixes
        let clashURL = store.clashControllerURL
        let clashSecret = store.clashControllerSecret
        let label = full ? L("自动接管", "Auto Failover") : L("恢复分流", "Restore Split Routing")
        store.runHardwareAction(stickID: id, label: label) {
            let before = await store.inspector.measure(usb: device.managementIP, target: target)
            guard !before.usb.isEmpty else { throw ADBError.commandFailed(L("USB 路由未就绪", "USB route not ready")) }
            let defaultIsDegradedWiFi = wifiL3Degraded && !wifiIface.isEmpty && before.defaultInterface == wifiIface
            if full && ((before.hasOtherPhysicalDefault && !defaultIsDegradedWiFi) || before.defaultInterface.hasPrefix("utun") || before.homeHijackedByTUN) {
                throw ADBError.commandFailed(L("检测到其他公网路由，保留现状", "Another internet route detected; keeping current state"))
            }
            let suspendedTUN = shouldBounceClashTUN
                ? await ClashTUNCoordinator.suspendTUNBeforeSplitIfEnabled(baseURL: clashURL, secret: clashSecret)
                : false
            var tunRestored = false
            func restoreTUNIfNeeded() async {
                if suspendedTUN && !tunRestored {
                    tunRestored = true
                    await ClashTUNCoordinator.restoreTUNAfterSplit(baseURL: clashURL, secret: clashSecret)
                }
            }
            do {
                try await store.httpClient.trial(NetworkPlan(route: full ? "full" : "split"), for: id)
            } catch {
                await restoreTUNIfNeeded()
                throw error
            }
            do {
                // Poll macOS DHCP/routing table up to 24s (when leaving Full -> Split, stick performs a 2s
                // software USB UDC replug so macOS & Clash TUN cleanly release en8 and rebind to Wi-Fi).
                var matched = false
                var latest = before
                for _ in 0..<12 {
                    try await Task.sleep(for: .seconds(2))
                    let stillWanted = await MainActor.run {
                        !self.isSleeping && (!full || (!store.macWiFiOnline && store.autoFailoverEnabled(for: id)))
                    }
                    guard stillWanted else {
                        throw ADBError.commandFailed(L("网络或休眠状态已变化，取消本次自动切换", "Link or sleep state changed; canceling failover"))
                    }
                    latest = await store.inspector.measure(usb: device.managementIP, target: target)
                    if Self.routeMatches(latest, full: full, requirePhysicalDefault: true) {
                        matched = true
                        break
                    }
                }
                guard matched else {
                    if full && wifiL3Degraded && latest.usbHasDefaultLease && !latest.physicalDefaultIsUSB {
                        throw ADBError.commandFailed(L("Wi-Fi 无外网，但 USB 网卡在 macOS 服务顺序中低于 Wi-Fi，请在系统设置将其拖到 Wi-Fi 上方", "Wi-Fi has no internet, but USB Ethernet is below Wi-Fi in macOS Service Order"))
                    }
                    throw ADBError.commandFailed(L("实际路由未通过检查，正在回退", "Route verification failed; rolling back"))
                }
                await restoreTUNIfNeeded()
                // Anti-blackhole shield: when leaving Full 4G -> Split, verify real HTTPS reachability
                // through macOS's default stack before confirming (catches both flapping hotel Wi-Fi
                // and Clash/VPN TUN staying stuck on en8).
                if !full {
                    latest = await store.inspector.measure(usb: device.managementIP, target: target)
                    try await Task.sleep(for: .milliseconds(1500))
                    var defaultOnline = await store.inspector.probeDefaultStackInternet()
                    if !defaultOnline {
                        try await Task.sleep(for: .seconds(2))
                        defaultOnline = await store.inspector.probeDefaultStackInternet()
                    }
                    if !defaultOnline {
                        let wifiDirect = wifiIface.isEmpty ? .unreachable : await store.inspector.probeWiFiInternet(interface: wifiIface)
                        if wifiDirect == .ok && latest.virtualRoute {
                            await MainActor.run {
                                self.tunRestoreBackoffUntil = Date().addingTimeInterval(300)
                                let alert = Self.tunBlackholeAlert(stickLabel: device.label)
                                store.assistantNote = alert.body
                                if store.smartAlertsEnabled {
                                    SMSNotifier.shared.postSmartAlert(
                                        id: "mysticks.tun.blackhole.\(id)",
                                        title: alert.title,
                                        body: alert.body
                                    )
                                }
                            }
                            throw ADBError.commandFailed(L("Wi-Fi 已通但本机 Clash/VPN TUN 仍绑定 USB 网卡，已自动回滚 4G 保网；请重开 Clash TUN 后再试", "Wi-Fi is online, but Clash/VPN TUN stayed bound to USB NIC; rolled back to Full 4G. Toggle TUN off/on, then retry."))
                        }
                        throw ADBError.commandFailed(L("Wi-Fi 刚刚波动断外网，已自动回滚 4G 保持不断网", "Wi-Fi lost internet during Split restore; rolled back to Full 4G"))
                    }
                }
                await store.ensureHTTPChannel(for: id)
                try await store.httpClient.trial(NetworkPlan(action: "confirm"), for: id)
                if shouldFlushZombies {
                    _ = await ClashTUNCoordinator.flushPublicConnections(
                        preserveSubnets: preserveSubnets,
                        preserveDomains: preserveDomains,
                        baseURL: clashURL,
                        secret: clashSecret
                    )
                }
                await MainActor.run {
                    self.autoRouteOwner = full ? id : nil
                    self.autoStartMB = device.monthlyUsedGB * 1024
                    store.updateStick(id) {
                        $0.paths = latest
                        $0.homeRoutingMode = full ? .full4GAndHome : .splitHomeOnly
                        $0.trialUntil = 0
                    }
                    store.assistantNote = L("\(device.label) 已\(label)", "\(device.label): \(label) active")
                    self.lastRouteChange = Date()
                    if store.smartAlertsEnabled {
                        let alert = Self.transitionAlert(
                            stickLabel: device.label,
                            full: full,
                            wifiState: wifiState,
                            wifiInterface: wifiIface,
                            restoreReason: restoreReason
                        )
                        SMSNotifier.shared.postSmartAlert(
                            id: "mysticks.autofailover.\(full ? "takeover" : "restore").\(id)",
                            title: alert.title,
                            body: alert.body
                        )
                    }
                }
            } catch {
                await store.ensureHTTPChannel(for: id)
                try? await store.httpClient.trial(NetworkPlan(action: "rollback"), for: id)
                await restoreTUNIfNeeded()
                // NEVER silently disable the user's persisted autoFailover preference on a transient sleep/DHCP error!
                await MainActor.run {
                    self.lastRouteChange = Date()
                    store.assistantNote = L("\(label)未完成，已保持原设置并稍后重试", "\(label) rolled back; preference preserved for retry")
                }
                throw error
            }
        }
    }
}
