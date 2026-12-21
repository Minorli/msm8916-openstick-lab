import AppKit
import Foundation
import Observation
import SwiftUI

extension StickStore {
    func toggleDemoMode() {
        guard !isBusyAction && !isScanningWiFi && runningSpeedTestRegion == nil else { showToast(L("请等待当前操作完成", "Please wait for the current operation to finish")); return }
        epoch += 1
        routes.reset()
        lastHTTPByteSample.removeAll()
        stopCallDurationTimer()
        fullProbes.removeAll()
        configRead.removeAll()
        archiveRevision.removeAll()
        sticks = Self.makeInitialSticks()
        demoModeEnabled.toggle()
        if demoModeEnabled {
            applyDemoData()
            showToast(L("已开启演示模式", "Demo Mode enabled"))
        } else {
            perStickAutoFailover.removeAll()
            perStickAutoBudgetMB.removeAll()
            perStickTestDomain.removeAll()
            positions.removeAll()
            for s in sticks { loadPersistedStickPrefs(for: s.id) }
            showToast(L("已退出演示模式", "Exited Demo Mode"))
            Task { [weak self] in
                await self?.pollOnce(showSuccessToast: false)
            }
        }
    }

    func applyDemoData() {
        updateStick(selectedStickID) { stick in
            stick.isConnected = true
            stick.isLiveHardware = false
            stick.transport = .mock
            stick.carrier = "中国联通 4G（模拟）"
            stick.dataAllowed = true
            stick.dataEnabled = true
            stick.modemState = "connected"
            stick.modemFailedReason = ""
            stick.ipAddress = "100.64.18.42"
            stick.latencyMs = 29
            stick.rf = RFMetrics(rsrp: -84, rsrq: -8, sinr: 17.6, band: "Band 3 · 1800 MHz", cellID: "0x04A21F", pci: 214, networkType: "LTE")
        }
    }

    func tickDemoTelemetry() {
        let now = Date()
        for idx in sticks.indices where sticks[idx].isConnected && !sticks[idx].airplaneMode {
            let down = max(0.5, 26.0 + Double.random(in: -8.0...12.0))
            let up = max(0.2, down * Double.random(in: 0.25...0.38))
            sticks[idx].currentDownloadMbps = (down * 10).rounded() / 10
            sticks[idx].currentUploadMbps = (up * 10).rounded() / 10
            sticks[idx].rf.rsrp = min(-72, max(-112, sticks[idx].rf.rsrp + Int.random(in: -1...1)))
            sticks[idx].trafficHistory.append(TrafficSample(timestamp: now, downloadMbps: down, uploadMbps: up))
            if sticks[idx].trafficHistory.count > 36 {
                sticks[idx].trafficHistory.removeFirst(sticks[idx].trafficHistory.count - 36)
            }
        }
    }
}
