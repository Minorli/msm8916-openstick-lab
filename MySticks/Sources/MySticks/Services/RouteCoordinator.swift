import Foundation

/// Serializes automatic failover decisions on the same actor as the device inventory.
/// A manual trial on either device takes precedence over route automation.
@MainActor
final class RouteCoordinator {
    private var linkChange = Date()
    private var lastRouteChange = Date.distantPast
    private var autoRouteOwner: String?
    private var autoStartMB: Double = 0
    private var healthFailures = 0
    private var lastPrimarySequence: UInt64 = 0
    private var lastPrimary: String?

    func linkChanged() { linkChange = Date() }

    func reset() {
        autoRouteOwner = nil
        lastPrimarySequence = 0
        healthFailures = 0
        lastRouteChange = .distantPast
        autoStartMB = 0
        lastPrimary = nil
        linkChanged()
    }

    func evaluate(in store: StickStore) {
        guard !store.demoModeEnabled, !store.isBusyAction, Date().timeIntervalSince(linkChange) > 7,
              Date().timeIntervalSince(lastRouteChange) > 25, store.sticks.allSatisfy({ !$0.isConnected || $0.trialUntil == 0 }) else { return }
        if store.activeConnectedStick?.paths.virtualRoute == true && autoRouteOwner == nil && (store.enableStandby || store.autoSwitch4GOnWiFiLoss) {
            store.assistantNote = "检测到 Mac 虚拟隧道，暂停自动接管"
            return
        }
        if store.enableStandby, let pair = FailoverPair.choose(store.sticks, previous: lastPrimary) {
            let (primary, secondary) = (pair.primary, pair.standby)
            if primary.id != lastPrimary { lastPrimary = primary.id; healthFailures = 0; lastPrimarySequence = 0 }
            guard primary.dataAllowed && !primary.airplaneMode else { return evaluateSingle(in: store) }
            if primary.sequence != lastPrimarySequence {
                lastPrimarySequence = primary.sequence
                healthFailures = primary.cellularReachable == false || !primary.dataEnabled ? healthFailures + 1 : 0
            }
            if (!primary.isConnected || healthFailures >= 3), secondary.cellularReachable == true,
               secondary.dataEnabled && secondary.dataAllowed && secondary.registrationState.lowercased() == "home",
               secondary.trafficWarning.isEmpty && !secondary.simKey.isEmpty && secondary.lastUpdate.map({ Date().timeIntervalSince($0) < 15 }) == true,
               secondary.homeReachable == true && secondary.monthlyUsedGB < secondary.monthlyLimitGB {
                handOver(primary, secondary, in: store)
                return
            }
        }
        evaluateSingle(in: store)
    }

    private func evaluateSingle(in store: StickStore) {
        guard let device = store.activeConnectedStick, device.isLiveHardware, !device.standby else { return }
        if let owner = autoRouteOwner, let current = store.sticks.first(where: {$0.id == owner && $0.isConnected}) {
            if current.standby || current.homeRoutingMode != .full4GAndHome { autoRouteOwner = nil; return }
            let over = current.monthlyUsedGB * 1024 - autoStartMB >= Double(store.autoBudgetMB)
            if store.macWiFiOnline || !store.autoSwitch4GOnWiFiLoss || over || current.isRoaming || !current.trafficWarning.isEmpty {
                if over || current.isRoaming || !current.trafficWarning.isEmpty { store.autoSwitch4GOnWiFiLoss = false }
                verifyAutomaticRoute(current, full: false, in: store)
            }
            return
        }
        guard store.autoSwitch4GOnWiFiLoss && !store.macWiFiOnline && device.homeRoutingMode == .splitHomeOnly,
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
            if full && (before.virtualRoute || (!before.internet.isEmpty && before.internet != before.usb)) {
                throw ADBError.commandFailed("检测到其他公网路由，保留现状")
            }
            try await store.httpClient.trial(NetworkPlan(route: full ? "full" : "split"), for: id)
            do {
                try await Task.sleep(for: .seconds(7))
                let after = await store.inspector.measure(usb: device.managementIP, target: target)
                let stillWanted = await MainActor.run { !full || (!store.macWiFiOnline && store.autoSwitch4GOnWiFiLoss) }
                guard stillWanted, after.viaUSB, (after.internet == after.usb) == full, (after.domestic == after.usb) == full else {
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
                if full { await MainActor.run { store.autoSwitch4GOnWiFiLoss = false } }
                throw error
            }
        }
    }

    private func handOver(_ main: StickDevice, _ backup: StickDevice, in store: StickStore) {
        lastRouteChange = Date()
        healthFailures = 0
        let mode = main.homeRoutingMode == .full4GAndHome || !store.macWiFiOnline ? "full" : "split"
        store.runHardwareAction(stickID: backup.id, label: "备用棒接管") {
            try await store.httpClient.trial(NetworkPlan(route:mode),for:backup.id)
            if main.isConnected {
                try await store.httpClient.trial(NetworkPlan(route:"reserve"),for:main.id)
            }
            try await Task.sleep(for:.seconds(7))
            let report = await store.inspector.measure(usb:backup.managementIP,target:PathReport.homeTarget(backup.homeDNSServer,backup.homeSubnets))
            guard report.viaUSB && (mode != "full" || (report.usb == report.internet && report.usb == report.domestic)) else {
                try? await store.httpClient.trial(NetworkPlan(action:"rollback"),for:backup.id)
                if main.isConnected { try? await store.httpClient.trial(NetworkPlan(action:"rollback"),for:main.id) }
                throw ADBError.commandFailed("备用路径未通过验证，自动回退")
            }
            try await store.httpClient.trial(NetworkPlan(action:"confirm"),for:backup.id)
            if main.isConnected { try await store.httpClient.trial(NetworkPlan(action:"confirm"),for:main.id) }
            await MainActor.run {
                store.selectedStickID = backup.id
                store.enableStandby = false
                store.assistantNote = "已切换到备用棒，请确认后再切回"
            }
        }
    }
}

/// Chooses which live stick carries traffic and which connected stick stands by.
/// Works for any pair of paired sticks, not only the two built-in boards.
struct FailoverPair {
    let primary: StickDevice
    let standby: StickDevice

    static func choose(_ sticks: [StickDevice], previous: String?) -> FailoverPair? {
        guard let standby = sticks.first(where: { $0.isConnected && $0.isLiveHardware && $0.standby }) else { return nil }
        let candidates = sticks.filter { $0.id != standby.id && !$0.standby && $0.isLiveHardware }
        // Keep the stick we were watching while it is unplugged: its loss is what triggers the handover.
        if let previous, let kept = candidates.first(where: { $0.id == previous }) {
            return FailoverPair(primary: kept, standby: standby)
        }
        let connected = candidates.filter(\.isConnected)
        guard let primary = connected.first(where: { $0.homeRoutingMode == .full4GAndHome }) ?? connected.first else { return nil }
        return FailoverPair(primary: primary, standby: standby)
    }

    /// A USB subnet per pairing slot so two sticks never share a gateway. Slot 1 keeps 10.167.9.1.
    static func standbyGateway(slot: Int?) -> String {
        let third = 8 + min(max(slot ?? 1, 0), 200)
        return "10.167.\(third).1/24"
    }
}
