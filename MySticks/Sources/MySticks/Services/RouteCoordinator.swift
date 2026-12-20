import Foundation

/// Serializes automatic 4G fallback decisions on the same actor as the device inventory.
/// A manual trial takes precedence over route automation.
@MainActor
final class RouteCoordinator {
    private var linkChange = Date()
    private var lastRouteChange = Date.distantPast
    private var autoRouteOwner: String?
    private var autoStartMB: Double = 0

    func linkChanged() { linkChange = Date() }

    func reset() {
        autoRouteOwner = nil
        lastRouteChange = .distantPast
        autoStartMB = 0
        linkChanged()
    }

    func evaluate(in store: StickStore) {
        guard !store.demoModeEnabled, !store.isBusyAction, Date().timeIntervalSince(linkChange) > 7,
              Date().timeIntervalSince(lastRouteChange) > 25, store.sticks.allSatisfy({ !$0.isConnected || $0.trialUntil == 0 }) else { return }
        if let device = store.activeConnectedStick,
           (device.paths.defaultInterface.hasPrefix("utun") || device.paths.homeHijackedByTUN),
           autoRouteOwner == nil && store.autoFailoverEnabled(for: device.id) {
            store.assistantNote = device.paths.homeHijackedByTUN
                ? "Mac 虚拟隧道劫持了家庭网段，暂停自动接管"
                : "检测到全局虚拟隧道接管默认路由，暂停自动接管"
            return
        }
        evaluateSingle(in: store)
    }

    private func evaluateSingle(in store: StickStore) {
        guard let device = store.activeConnectedStick, device.isLiveHardware else { return }
        if let owner = autoRouteOwner, let current = store.sticks.first(where: { $0.id == owner && $0.isConnected }) {
            if current.homeRoutingMode != .full4GAndHome { autoRouteOwner = nil; return }
            let over = current.monthlyUsedGB * 1024 - autoStartMB >= Double(store.autoBudgetMB(for: current.id))
            let enabled = store.autoFailoverEnabled(for: current.id)
            if store.macWiFiOnline || !enabled || over || current.isRoaming || !current.trafficWarning.isEmpty {
                if over || current.isRoaming || !current.trafficWarning.isEmpty {
                    store.setAutoFailover(false, for: current.id)
                }
                verifyAutomaticRoute(current, full: false, in: store)
            }
            return
        }
        guard store.autoFailoverEnabled(for: device.id) && !store.macWiFiOnline && device.homeRoutingMode == .splitHomeOnly,
              device.dataAllowed && device.dataEnabled && device.registrationState.lowercased() == "home",
              !device.simKey.isEmpty && device.trafficWarning.isEmpty && !device.homeSubnets.isEmpty,
              device.cellularReachable == true && device.monthlyUsedGB < device.monthlyLimitGB else { return }
        verifyAutomaticRoute(device, full: true, in: store)
    }

    private func verifyAutomaticRoute(_ device: StickDevice, full: Bool, in store: StickStore) {
        lastRouteChange = Date()
        let id = device.id
        let target = PathReport.homeTarget(device.homeDNSServer, device.homeSubnets)
        let label = full ? "自动接管" : "恢复分流"
        store.runHardwareAction(stickID: id, label: label) {
            let before = await store.inspector.measure(usb: device.managementIP, target: target)
            guard !before.usb.isEmpty else { throw ADBError.commandFailed("USB 路由未就绪") }
            if full && (before.hasOtherPhysicalDefault || before.defaultInterface.hasPrefix("utun") || before.homeHijackedByTUN) {
                throw ADBError.commandFailed("检测到其他公网路由，保留现状")
            }
            try await store.httpClient.trial(NetworkPlan(route: full ? "full" : "split"), for: id)
            do {
                try await Task.sleep(for: .seconds(7))
                let after = await store.inspector.measure(usb: device.managementIP, target: target)
                let stillWanted = await MainActor.run { !full || (!store.macWiFiOnline && store.autoFailoverEnabled(for: id)) }
                let routeApplied = after.virtualRoute
                    ? (after.physicalDefaultIsUSB == full)
                    : ((after.internet == after.usb) == full && (after.domestic == after.usb) == full)
                guard stillWanted, after.viaUSB, routeApplied else {
                    throw ADBError.commandFailed("实际路由未通过检查，正在回退")
                }
                try await store.httpClient.trial(NetworkPlan(action: "confirm"), for: id)
                await MainActor.run {
                    self.autoRouteOwner = full ? id : nil
                    self.autoStartMB = device.monthlyUsedGB * 1024
                    store.assistantNote = "\(device.label) 已\(label)"
                    self.lastRouteChange = Date()
                }
            } catch {
                try? await store.httpClient.trial(NetworkPlan(action: "rollback"), for: id)
                if full { await MainActor.run { store.setAutoFailover(false, for: id) } }
                throw error
            }
        }
    }
}
