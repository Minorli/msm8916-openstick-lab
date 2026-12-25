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
}
