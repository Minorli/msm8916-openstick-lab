import Foundation

struct CellNeighbor: Identifiable, Codable, Hashable, Sendable {
    let pci: Int
    let earfcn: Int?
    let rsrp: Double
    let rsrq: Double
    let rssi: Double
    let scope: String

    var id: String { "\(scope)-\(earfcn ?? 0)-\(pci)" }

    var scopeLabel: String {
        switch scope {
        case "serving": return L("服务小区", "Serving")
        case "inter": return L("异频邻区", "Inter-Freq")
        default: return L("同频邻区", "Intra-Freq")
        }
    }
}

struct CellLocationReport: Codable, Hashable, Sendable {
    let checkedAt: Int64
    let plmn: String
    let tac: String
    let globalCellID: String
    let earfcn: Int
    let band: String
    let servingPCI: Int
    let locEngineLock: String
    let neighbors: [CellNeighbor]

    enum CodingKeys: String, CodingKey {
        case checkedAt = "checked_at"
        case plmn, tac, earfcn, band, neighbors
        case globalCellID = "global_cell_id"
        case servingPCI = "serving_pci"
        case locEngineLock = "loc_engine_lock"
    }
}

struct SmartAlertItem: Equatable, Sendable {
    let id: String
    let title: String
    let body: String
    let logMessage: String
}

/// Noise-free alert evaluator with sustain windows, hysteresis, and per-stick cooldowns.
/// Designed to surface genuinely actionable risks (thermal, quota milestones, rapid cellular
/// drain, forgotten full-4G on Wi-Fi, international roaming, sustained dead-zone signal, or
/// lost home tunnel) without ever spamming notifications.
final class SmartAlertEngine {
    struct Snapshot {
        let stickID: String
        let label: String
        let simKey: String
        let temperatureC: Double?
        let monthlyUsedGB: Double
        let monthlyLimitGB: Double
        let totalCellularBytes: UInt64
        let dataEnabled: Bool
        let isRoaming: Bool
        let rsrp: Int
        let freshRF: Bool
        let homeRoutingMode: HomeRoutingMode
        let macWiFiOnline: Bool
        let wgConfigured: Bool
        let wgActive: Bool
        let homeReachable: Bool?
    }

    private var highTempSince: [String: Date] = [:]
    private var lastHighTempAlertAt: [String: Date] = [:]

    private var firedQuotaMilestones: Set<String> = []
    private var burstWindow: [String: [(date: Date, bytes: UInt64)]] = [:]
    private var lastBurstAlertAt: [String: Date] = [:]

    private var full4GWithWiFiSince: [String: Date] = [:]
    private var lastFull4GReminderAt: [String: Date] = [:]

    private var seenRoamingSIMs: Set<String> = []

    private var weakSignalSince: [String: Date] = [:]
    private var lastWeakSignalAlertAt: [String: Date] = [:]

    private var homeDownSince: [String: Date] = [:]
    private var lastHomeDownAlertAt: [String: Date] = [:]

    func evaluate(_ s: Snapshot, now: Date = Date()) -> [SmartAlertItem] {
        var alerts: [SmartAlertItem] = []

        // 1. Sustained high temperature (>= 78°C for >= 30s; 15m cooldown; resets < 72°C)
        if let tempC = s.temperatureC {
            if tempC < 72.0 {
                highTempSince[s.stickID] = nil
            } else if tempC >= 78.0 {
                if let since = highTempSince[s.stickID] {
                    let cooled = lastHighTempAlertAt[s.stickID].map { now.timeIntervalSince($0) >= 15 * 60 } ?? true
                    if now.timeIntervalSince(since) >= 30 && cooled {
                        lastHighTempAlertAt[s.stickID] = now
                        let msg = L(
                            String(format: "机身温度持续偏高（%.1f°C），请移至通风处，避免置于密闭包内或暴晒。", tempC),
                            String(format: "Sustained high temperature (%.1f°C). Move the stick to a ventilated spot.", tempC)
                        )
                        alerts.append(SmartAlertItem(
                            id: "mysticks.thermal.\(s.stickID)",
                            title: L("设备温度偏高 · \(s.label)", "High Temperature · \(s.label)"),
                            body: msg,
                            logMessage: msg
                        ))
                    }
                } else {
                    highTempSince[s.stickID] = now
                }
            }
        }

        // 2. Monthly quota milestones (75% / 90% / 100%, once per month per SIM)
        if s.monthlyLimitGB > 0 && s.monthlyUsedGB > 0 {
            let pct = (s.monthlyUsedGB / s.monthlyLimitGB) * 100.0
            let ym = Self.yearMonthKey(now)
            let simTag = s.simKey.isEmpty ? s.stickID : s.simKey
            for milestone in [100, 90, 75] where pct >= Double(milestone) {
                let key = "\(simTag)|\(ym)|\(milestone)"
                if firedQuotaMilestones.insert(key).inserted {
                    // Also mark lower milestones as satisfied so jumping straight to 92% doesn't fire 75% too.
                    for lower in [75, 90, 100] where lower < milestone {
                        firedQuotaMilestones.insert("\(simTag)|\(ym)|\(lower)")
                    }
                    let msg = L(
                        String(format: "本月 4G 流量已用 %.2f / %.0f GB（已达 %d%%）。", s.monthlyUsedGB, s.monthlyLimitGB, milestone),
                        String(format: "Monthly 4G usage reached %.2f / %.0f GB (%d%%).", s.monthlyUsedGB, s.monthlyLimitGB, milestone)
                    )
                    alerts.append(SmartAlertItem(
                        id: "mysticks.quota.\(s.stickID).\(milestone)",
                        title: milestone >= 100
                            ? L("月度流量已用尽 · \(s.label)", "Monthly Quota Reached · \(s.label)")
                            : L("流量阶段提醒 · \(s.label)", "Data Usage Alert · \(s.label)"),
                        body: msg,
                        logMessage: msg
                    ))
                }
                break
            }
        }

        // 3. Rapid cellular drain (>= 150 MiB within 3 minutes; 30m cooldown)
        if s.dataEnabled && s.totalCellularBytes > 0 {
            var samples = burstWindow[s.stickID] ?? []
            if let last = samples.last, s.totalCellularBytes < last.bytes {
                samples.removeAll()
            }
            samples.append((now, s.totalCellularBytes))
            let cutoff = now.addingTimeInterval(-180)
            samples.removeAll { $0.date < cutoff }
            burstWindow[s.stickID] = samples
            if let first = samples.first, samples.count >= 2 {
                let deltaBytes = s.totalCellularBytes - first.bytes
                let deltaMB = Double(deltaBytes) / 1_048_576.0
                let cooled = lastBurstAlertAt[s.stickID].map { now.timeIntervalSince($0) >= 30 * 60 } ?? true
                if deltaMB >= 150.0 && cooled {
                    lastBurstAlertAt[s.stickID] = now
                    let msg = L(
                        String(format: "最近 3 分钟内蜂窝流量快速消耗 %.0f MB，请确认是否误走 4G 下载大文件或系统更新。", deltaMB),
                        String(format: "Rapid cellular drain: %.0f MB used in 3 minutes. Check for large downloads or updates.", deltaMB)
                    )
                    alerts.append(SmartAlertItem(
                        id: "mysticks.burst.\(s.stickID)",
                        title: L("流量快速消耗提醒 · \(s.label)", "Rapid Cellular Drain · \(s.label)"),
                        body: msg,
                        logMessage: msg
                    ))
                }
            }
        } else {
            burstWindow[s.stickID] = nil
        }

        // 4. Forgotten full-4G routing while Mac Wi-Fi is online (>= 15m sustained; 2h cooldown)
        if s.dataEnabled && s.macWiFiOnline && s.homeRoutingMode == .full4GAndHome {
            if let since = full4GWithWiFiSince[s.stickID] {
                let cooled = lastFull4GReminderAt[s.stickID].map { now.timeIntervalSince($0) >= 2 * 3600 } ?? true
                if now.timeIntervalSince(since) >= 15 * 60 && cooled {
                    lastFull4GReminderAt[s.stickID] = now
                    let msg = L(
                        "Mac Wi-Fi 已在线，但设备仍处于「全量走 4G」模式已超过 15 分钟；如无需继续耗费蜂窝流量，可切回仅回家分流。",
                        "Mac Wi-Fi is online, but the stick has remained in Full 4G routing for over 15 minutes. Switch back to Split Home to save data."
                    )
                    alerts.append(SmartAlertItem(
                        id: "mysticks.full4g.\(s.stickID)",
                        title: L("当前仍为全量走 4G · \(s.label)", "Still on Full 4G Routing · \(s.label)"),
                        body: msg,
                        logMessage: msg
                    ))
                }
            } else {
                full4GWithWiFiSince[s.stickID] = now
            }
        } else {
            full4GWithWiFiSince[s.stickID] = nil
        }

        // 5. Roaming activation alert (once per SIM session)
        let roamKey = s.simKey.isEmpty ? s.stickID : s.simKey
        if s.dataEnabled && s.isRoaming {
            if seenRoamingSIMs.insert(roamKey).inserted {
                let msg = L(
                    "当前已接入漫游蜂窝网络并开启数据，请注意确认套餐漫游资费。",
                    "Connected to a roaming cellular network with mobile data enabled. Verify your roaming plan."
                )
                alerts.append(SmartAlertItem(
                    id: "mysticks.roaming.\(s.stickID)",
                    title: L("已进入数据漫游 · \(s.label)", "Data Roaming Active · \(s.label)"),
                    body: msg,
                    logMessage: msg
                ))
            }
        } else if !s.isRoaming {
            seenRoamingSIMs.remove(roamKey)
        }

        // 6. Sustained extreme weak signal (RSRP <= -118 dBm for >= 2m; 60m cooldown; resets >= -108 dBm)
        if s.dataEnabled && s.freshRF && s.rsrp < 0 {
            if s.rsrp >= -108 {
                weakSignalSince[s.stickID] = nil
            } else if s.rsrp <= -118 {
                if let since = weakSignalSince[s.stickID] {
                    let cooled = lastWeakSignalAlertAt[s.stickID].map { now.timeIntervalSince($0) >= 60 * 60 } ?? true
                    if now.timeIntervalSince(since) >= 120 && cooled {
                        lastWeakSignalAlertAt[s.stickID] = now
                        let msg = L(
                            "蜂窝信号持续极弱（RSRP \(s.rsrp) dBm），接近断流边缘，建议将棒子移近窗边或开阔处。",
                            "Sustained very weak signal (RSRP \(s.rsrp) dBm). Move the stick closer to a window for better reception."
                        )
                        alerts.append(SmartAlertItem(
                            id: "mysticks.signal.\(s.stickID)",
                            title: L("蜂窝信号极弱 · \(s.label)", "Very Weak Cellular Signal · \(s.label)"),
                            body: msg,
                            logMessage: msg
                        ))
                    }
                } else {
                    weakSignalSince[s.stickID] = now
                }
            }
        } else {
            weakSignalSince[s.stickID] = nil
        }

        // 7. Home WireGuard tunnel outage (>= 2m unreachable while 4G is up; 30m cooldown)
        if s.dataEnabled && s.wgConfigured && s.wgActive && s.homeReachable == false {
            if let since = homeDownSince[s.stickID] {
                let cooled = lastHomeDownAlertAt[s.stickID].map { now.timeIntervalSince($0) >= 30 * 60 } ?? true
                if now.timeIntervalSince(since) >= 120 && cooled {
                    lastHomeDownAlertAt[s.stickID] = now
                    let msg = L(
                        "4G 链路正常，但回家 WireGuard 隧道已连续 2 分钟未响应，设备正在自动尝试重连。",
                        "4G link is healthy, but the home WireGuard tunnel has been unreachable for 2 minutes. Reconnecting automatically."
                    )
                    alerts.append(SmartAlertItem(
                        id: "mysticks.homewg.\(s.stickID)",
                        title: L("回家隧道失联 · \(s.label)", "Home Tunnel Unreachable · \(s.label)"),
                        body: msg,
                        logMessage: msg
                    ))
                }
            } else {
                homeDownSince[s.stickID] = now
            }
        } else {
            homeDownSince[s.stickID] = nil
        }

        return alerts
    }

    private static func yearMonthKey(_ date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", comps.year ?? 0, comps.month ?? 0)
    }
}
