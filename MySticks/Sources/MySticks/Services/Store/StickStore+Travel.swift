import AppKit
import Foundation
import Observation
import SwiftUI

extension StickStore {
    // MARK: - Travel and recovery

    func startPlan(_ plan: NetworkPlan, id: String) {
        guard !demoModeEnabled else { showToast("演示模式不会修改设备"); return }
        if plan.route == "full", let device = sticks.first(where: {$0.id==id}),
           device.isRoaming || device.monthlyUsedGB >= device.monthlyLimitGB {
            showToast("漫游中或已达月预算，未应用全量预设")
            return
        }
        if let ap = plan.hotspot_gateway {
            let proposed = ap.split(separator: "/").first.map(String.init) ?? ""
            if sticks.contains(where: { $0.isConnected && $0.managementIP == proposed }) {
                showToast("热点网段与 USB 网段冲突")
                return
            }
        }
        if !plan.gateway.isEmpty {
            let proposed = plan.gateway.split(separator:"/").first.map(String.init) ?? ""
            if sticks.contains(where: { $0.id != id && $0.isConnected && $0.managementIP == proposed }) {
                showToast("网段与另一只棒冲突")
                return
            }
        }
        if plan.route == "split" && !macWiFiOnline { showToast("请先连接 Wi-Fi"); return }
        runHardwareAction(stickID: id, label: plan.action == "start" ? "网络试用" : (plan.action == "confirm" ? "保留配置" : "恢复原设置")) {
            try await self.httpClient.trial(plan, for:id)
            await MainActor.run { self.updateStick(id) { $0.paths.checked = .distantPast } }
        }
    }

    func checkDomain(_ domain: String) {
        let device = selectedStick
        dnsResult = "正在检查…"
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
            positions[id,default:[]].append(contentsOf:samples.values)
            if samples.isEmpty { showToast("未获得有效射频样本") }
        }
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
                self.showToast("自检失败：\(error.localizedDescription)")
            }
        }
    }
}
