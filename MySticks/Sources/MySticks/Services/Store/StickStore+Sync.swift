import AppKit
import Foundation
import Observation
import SwiftUI

extension StickStore {
    // MARK: - P0/P1/P2 Hardening, Backup Vault, WireGuard, Webhook & eUICC

    func ensureHTTPChannel(for id: String) async {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        var serial = stick.adbSerial
        let currentDevices = (try? await bridge.listDevices()) ?? []
        let serialOnline = serial.map { s in currentDevices.contains(where: { $0.serial == s }) } ?? false
        if !serialOnline {
            for _ in 0..<6 {
                if let devices = try? await bridge.listDevices(),
                   let match = devices.first(where: { DeviceRegistry().id(for: $0.serial) == id }) {
                    serial = match.serial
                    break
                }
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
        guard let serial else { return }
        let port = bridge.localAgentPort(for: id, serial: serial)
        await bridge.ensureAgentForward(serial: serial, localPort: port)
        await httpClient.setBaseURL("http://127.0.0.1:\(port)", for: id)
    }

    func enrichFromStickdHTTP(stickID: String, localPort: Int, usbIP: String? = nil) async -> Bool {
        guard !demoModeEnabled, let previous = sticks.first(where: { $0.id == stickID }) else { return false }
        let generation = epoch
        do {
            let (st, baseURL) = try await httpClient.fetchStatus(
                for: stickID,
                localPort: localPort,
                boardID: previous.boardID,
                usbIP: usbIP,
                background: !isInteractiveUIVisible
            )
            guard generation == epoch else { return false }
            let nowUnix = Int64(Date().timeIntervalSince1970)
            let drift = Int(nowUnix - st.systemTimeUnix)

            // P0.1: Auto-sync stick RTC clock whenever drift > 5 seconds (prevents WireGuard/TLS failures!)
            var clockSynced = false
            if abs(drift) > 5 && (st.trialUntil ?? 0) == 0 {
                do {
                    try await httpClient.syncSystemTime(unix: nowUnix, for: stickID)
                    clockSynced = true
                    appendLog(to: stickID, level: .ok, message: "检测到棒内无电池时钟偏差 \(drift)s，已自动对齐至 Mac 标准时间")
                } catch {
                    appendLog(to: stickID, level: .warn, message: "自动对时失败，稍后重试：\(error.localizedDescription)")
                }
            }

            let wantsConfig = !configRead.contains(stickID) && baseURL.contains("127.0.0.1")
            let fetchedPIN = wantsConfig ? (try? await httpClient.fetchWebPIN(for: stickID)) ?? "" : ""
            let fetchedHook = wantsConfig ? try? await httpClient.fetchWebhookConfig(for: stickID) : nil
            let fetchedWG = wantsConfig ? try? await httpClient.fetchWireGuard(for: stickID) : nil
            guard generation == epoch else { return false }
            if wantsConfig && fetchedWG != nil && fetchedHook != nil && !fetchedPIN.isEmpty { configRead.insert(stickID) }
            let fetchArchive = archiveRevision[stickID] != st.archiveRevision || previous.smsArchiveCount != st.smsArchiveCount
            let archive = fetchArchive ? try? await httpClient.fetchSMSArchive(for: stickID) : nil
            let fetchedArchive = archive ?? []
            let initial = archiveRevision[stickID] == nil
            var report = previous.paths
            if Date().timeIntervalSince(report.checked) > 12 || previous.managementIP != st.usbIP ||
               previous.trialUntil != (st.trialUntil ?? 0) || previous.homeSubnets != st.homeSubnets ||
               previous.homeRoutingMode != (st.homeRoutingMode == "full" ? .full4GAndHome : .splitHomeOnly) {
                report = await inspector.measure(usb: st.usbIP, target: PathReport.homeTarget(st.homeDNSServer, st.homeSubnets))
            }
            guard generation == epoch else { return false }
            if archive != nil { archiveRevision[stickID] = st.archiveRevision }

            let resolvedLiveCalls: [LiveCallRecord] = (st.activeCalls ?? []).map { c in
                LiveCallRecord(
                    id: c.id,
                    number: c.number,
                    direction: c.direction,
                    state: c.state,
                    stateReason: c.stateReason,
                    audioPort: c.audioPort
                )
            }
            let liveSMSConverted: [LiveSMSItem] = st.smsItems.map {
                LiveSMSItem(id: $0.id, number: $0.number, text: $0.text, timestamp: $0.timestamp, state: $0.state)
            }
            let mergedThreads = mergeSMSThreads(stickID: stickID, live: liveSMSConverted, archived: fetchedArchive)

            let dailyPoints: [DailyTrafficPoint] = (st.dailyTraffic ?? []).map {
                DailyTrafficPoint(date: $0.date, rxBytes: $0.rxBytes, txBytes: $0.txBytes)
            }
            let nowDate = Date()
            var httpDlMbps: Double?
            var httpUlMbps: Double?
            if let prev = lastHTTPByteSample[stickID], previous.simKey == st.simKey,
               previous.trafficWarning == (st.trafficWarning ?? "") {
                let dt = max(0.5, nowDate.timeIntervalSince(prev.date))
                if st.rxBytesTotal >= prev.rx && st.txBytesTotal >= prev.tx {
                    httpDlMbps = Double(st.rxBytesTotal - prev.rx) * 8.0 / dt / 1_000_000.0
                    httpUlMbps = Double(st.txBytesTotal - prev.tx) * 8.0 / dt / 1_000_000.0
                }
            }
            lastHTTPByteSample[stickID] = (st.rxBytesTotal, st.txBytesTotal, nowDate)

            updateStick(stickID) { s in
                if !st.hostname.isEmpty && st.hostname != "unknown" {
                    s.nickname = st.hostname
                }
                s.lastUpdate = nowDate
                s.paths = report
                s.simKey = st.simKey ?? ""
                s.archiveError = st.archiveError ?? ""
                s.trafficWarning = st.trafficWarning ?? ""
                s.networkEvents = st.events ?? []
                s.airplaneMode = st.airplane ?? false
                s.dataAllowed = st.dataAllowed ?? false
                s.sequence = st.sequence ?? 0
                s.cellularReachable = st.cellularReachable
                s.homeReachable = st.homeReachable
                s.wgHandshake = st.wgHandshake ?? 0
                s.trialUntil = st.trialUntil ?? 0
                s.standalone = st.standalone ?? ""
                s.wwanIPv6 = st.wwanIPv6 ?? ""
                s.temperatureC = st.temperature ?? 0
                s.thermalZones = st.thermalZones ?? [:]
                s.watchdogActive = st.watchdogActive ?? false
                s.watchdogTimeoutSec = st.watchdogTimeoutSec ?? 0
                s.hwButtonReady = st.hwButtonReady ?? false
                s.bamDmuxNoPM = st.bamDmuxNoPM ?? false
                s.usbHIDActive = st.usbHIDActive ?? false
                s.hidJigglerActive = st.hidJigglerActive ?? false
                s.usbMassStorageActive = st.usbMassStorageActive ?? false
                s.usbMassStorageRO = st.usbMassStorageRO ?? true
                s.usbDriveSizeMB = st.usbDriveSizeMB ?? 512
                s.usbDriveUsedMB = st.usbDriveUsedMB ?? 0
                s.usbACMActive = st.usbACMActive ?? false
                s.ttlFixValue = st.ttlFixValue ?? 0
                s.hotspotLimitMbps = st.hotspotLimitMbps ?? 0
                s.blockedMACs = st.blockedMACs ?? []
                s.nftAvailable = st.nftAvailable ?? false
                s.smartHealEnabled = st.smartHealEnabled ?? true
                s.smartHealCount = st.smartHealCount ?? 0
                s.lastSmartHealAt = st.lastSmartHealAt ?? 0
                s.lastSmartHealReason = st.lastSmartHealReason ?? ""
                s.smsCommandsEnabled = st.smsCommandsEnabled ?? false
                s.dropzoneFileCount = st.dropzoneFileCount ?? 0
                s.dropzoneUsedBytes = st.dropzoneUsedBytes ?? 0
                s.sensorValues = [st.temperature.map { String(format:"%.1f °C", $0) },
                                  st.voltage.map { String(format:"%.2f V", $0) },
                                  st.current.map { String(format:"%.2f A", $0) }].compactMap { $0 }.joined(separator:"  ·  ")
                s.uptimeSeconds = st.uptimeSeconds
                s.modemState = st.modemState
                s.modemFailedReason = st.modemFailedReason
                s.carrier = st.operatorName.isEmpty ? st.modemState : st.operatorName
                s.memoryUsedMB = st.memUsedMB
                s.cpuMHz = st.cpuMHz
                s.apn = st.apn
                s.activeSIMSlot = st.activeSIMSlot
                s.supportsDualSIMSwitch = st.supportsSIMSwitch
                s.supportedBands = st.supportedBands
                s.voiceEmergencyOnly = st.voiceEmergencyOnly
                s.ipAddress = st.wwanIP
                s.managementIP = st.usbIP
                s.wifiIP = st.wifiIP
                s.hotspotFingerprint = st.hotspotFingerprint ?? ""
                s.wifiRole = st.wifiRole == "ap" ? .hotspotAP : (st.wifiRole == "sta" ? .clientSTA : .off)
                s.connectedSTASSID = st.connectedSTASSID
                s.hotspot.enabled = st.wifiEnabled
                s.hotspot.ssid = st.wifiSSID
                s.hotspot.channel = st.wifiChannel
                s.hotspot.connectedClients = st.wifiClients.map {
                    ConnectedClient(
                        name: $0.name,
                        ipAddress: $0.ipAddress,
                        mac: $0.mac ?? "",
                        signalRSSI: $0.signalRSSI,
                        rxBytes: $0.rxBytes ?? 0,
                        txBytes: $0.txBytes ?? 0,
                        blocked: $0.blocked ?? false
                    )
                }
                s.socks5Running = st.socks5Running
                if let slot = DeviceRegistry().slot(for: stickID) { s.socks5Port = 10808 + slot }
                s.homeRoutingMode = st.homeRoutingMode == "full" ? .full4GAndHome : .splitHomeOnly
                s.homeSubnets = st.homeSubnets
                s.freshRF = (st.rsrp ?? 0) < 0 && (st.rsrq ?? 0) < 0 && st.sinr != nil
                s.rf.networkType = st.accessTech.uppercased()
                s.iccid = st.iccid ?? ""
                s.imsi = st.imsi ?? ""
                s.ownNumber = st.ownNumber ?? ""
                s.transport = baseURL.contains("127.0.0.1") ? .stickdHTTP : .usbEthernet
                s.systemTimeDriftSec = clockSynced ? 0 : drift
                s.registrationState = st.registrationState
                if let opCode = st.operatorCode, !opCode.isEmpty { s.operatorCode = opCode }
                if let de = st.dataEnabled { s.dataEnabled = de }
                if let dr = st.dataRoaming { s.dataRoaming = dr }
                let httpUSBActive = (st.usbIP != "—" && !st.usbIP.isEmpty && st.detectedUSBProtocol != "仅 ADB 调试")
                if st.wifiEnabled && httpUSBActive {
                    s.workMode = .hybrid
                } else if st.wifiEnabled {
                    s.workMode = .wifiHotspot
                } else {
                    s.workMode = .usbDirect
                }
                s.flashGuardEnabled = st.flashGuardEnabled
                s.mssClampingActive = st.mssClampingActive
                s.sshWeakPasswordWarn = st.sshWeakPasswordWarn
                s.wgInstalled = fetchedWG?.installed ?? st.wgInstalled
                s.wgConfigured = fetchedWG?.configured ?? st.wgConfigured
                s.wgActive = fetchedWG?.active ?? st.wgActive
                let egressRaw = fetchedWG?.egressMode ?? st.wgEgressMode ?? (s.wgActive ? "home" : "off")
                s.wgEgressMode = WireGuardEgressMode(apiValue: egressRaw)
                if let redacted = fetchedWG?.configRedacted {
                    s.wgConfigPreview = redacted
                }
                if !st.vpnStatusSummary.isEmpty {
                    s.vpnStatusSummary = st.vpnStatusSummary
                }
                s.homeDNSServer = st.homeDNSServer
                s.homeDNSSuffixes = st.homeDNSSuffixes
                s.powerSource = st.powerSource
                s.smsArchiveCount = max(st.smsArchiveCount, fetchedArchive.count)
                s.lpacInstalled = st.lpacInstalled
                s.monthlyUsedGB = Double(st.monthlyRxBytes + st.monthlyTxBytes) / 1_073_741_824.0
                if let trx = st.todayRxBytes, let ttx = st.todayTxBytes {
                    s.todayUsedMB = Double(trx + ttx) / 1_048_576.0
                }
                if let srx = st.sessionRxBytes, let stx = st.sessionTxBytes {
                    s.sessionUsedMB = Double(srx + stx) / 1_048_576.0
                }
                s.dailyTraffic = dailyPoints
                if let dl = httpDlMbps, let ul = httpUlMbps {
                    s.currentDownloadMbps = (dl * 100).rounded() / 100
                    s.currentUploadMbps = (ul * 100).rounded() / 100
                    s.trafficHistory.append(TrafficSample(timestamp: nowDate, downloadMbps: dl, uploadMbps: ul))
                    if s.trafficHistory.count > 48 {
                        s.trafficHistory.removeFirst(s.trafficHistory.count - 48)
                    }
                }
                if let imei = st.imei, !imei.isEmpty { s.imei = imei }
                if let own = st.ownNumber, !own.isEmpty { s.ownNumber = own }
                if let iccid = st.iccid, !iccid.isEmpty { s.iccid = iccid }
                if let imsi = st.imsi, !imsi.isEmpty { s.imsi = imsi }
                if let simOp = st.simOperatorName, !simOp.isEmpty { s.simOperatorName = simOp }
                if let rsrp = st.rsrp, rsrp != 0 { s.rf.rsrp = Int(rsrp.rounded()) }
                if let rsrq = st.rsrq, rsrq != 0 { s.rf.rsrq = Int(rsrq.rounded()) }
                if let sinr = st.sinr, sinr != 0 { s.rf.sinr = (sinr * 10).rounded() / 10 }
                if let band = st.activeBand, !band.isEmpty { s.rf.band = band }
                if let earfcn = st.earfcn, earfcn > 0 { s.earfcn = earfcn }
                if let pciStr = st.pci, let pciInt = Int(pciStr) { s.rf.pci = pciInt }
                if let cid = st.cellID, !cid.isEmpty { s.rf.cellID = cid }
                if let tac = st.tac, !tac.isEmpty { s.tac = tac }
                if let cb = st.currentBands, !cb.isEmpty { s.currentBands = cb }
                if let am = st.allowedMode, !am.isEmpty { s.allowedMode = am }
                if let lm = st.ledsMuted { s.ledsMuted = lm }
                s.liveCalls = resolvedLiveCalls
                if s.isSIMMissing {
                    s.voiceCapability = .unavailable
                } else if s.hasSoundCard {
                    s.voiceCapability = .csFallbackOnly
                } else if !s.voiceEmergencyOnly {
                    s.voiceCapability = .signalingReadyNoAudio
                } else {
                    s.voiceCapability = .untested
                }
                if archive != nil { s.smsThreads = mergedThreads }
                if !fetchedPIN.isEmpty { s.webPIN = fetchedPIN }
                if let h = fetchedHook {
                    s.webhookURL = h.webhookURL
                    s.webhookKind = h.webhookKind
                    s.webhookFilter = h.webhookFilter ?? ""
                    s.autoCleanSIMSlots = h.autoCleanSIMSlots
                }
            }

            // Sync active call timer with real modem call state for selected stick
            if stickID == selectedStickID {
                if let active = resolvedLiveCalls.first(where: { $0.isActiveOrConnecting }) {
                    if activeCallNumber != active.number {
                        activeCallNumber = active.number
                        activeCallDuration = 0
                        startCallDurationTimer()
                    }
                } else if !demoModeEnabled, activeCallNumber != nil {
                    stopCallDurationTimer()
                }
            }

            // Evaluate noise-free smart alerts (thermal, quota, burst drain, full-4G on Wi-Fi, roaming, dead-zone signal, home WG outage)
            if smartAlertsEnabled, let updatedStick = sticks.first(where: { $0.id == stickID }) {
                let alertSnap = SmartAlertEngine.Snapshot(
                    stickID: stickID,
                    label: updatedStick.label,
                    simKey: updatedStick.simKey,
                    temperatureC: st.temperature,
                    monthlyUsedGB: updatedStick.monthlyUsedGB,
                    monthlyLimitGB: updatedStick.monthlyLimitGB,
                    totalCellularBytes: st.rxBytesTotal &+ st.txBytesTotal,
                    dataEnabled: updatedStick.dataEnabled && !updatedStick.isBasebandBooting && !updatedStick.isSIMMissing,
                    isRoaming: updatedStick.registrationState.lowercased().contains("roaming"),
                    rsrp: updatedStick.rf.rsrp,
                    freshRF: updatedStick.freshRF,
                    homeRoutingMode: updatedStick.homeRoutingMode,
                    macWiFiOnline: macWiFiOnline,
                    wgConfigured: updatedStick.wgConfigured,
                    wgActive: updatedStick.wgActive,
                    homeReachable: updatedStick.homeReachable
                )
                for alert in alertEngine.evaluate(alertSnap, now: nowDate) {
                    SMSNotifier.shared.postSmartAlert(id: alert.id, title: alert.title, body: alert.body)
                    appendLog(to: stickID, level: .warn, message: alert.logMessage)
                }
            }

            // Notify on newly ringing incoming calls
            for call in resolvedLiveCalls where call.isRingingIn {
                let key = "\(stickID)|call|\(call.id)|\(call.number)"
                if seenIncomingCallKeys.insert(key).inserted {
                    SMSNotifier.shared.postIncomingCall(number: call.number, stickLabel: stickID)
                    appendLog(to: stickID, level: .info, message: "收到来电")
                }
            }

            for item in fetchedArchive where item.state == "received" {
                if seenIncomingSMSKeys.insert(stickID + item.key).inserted && !initial {
                    let msg = SMSMessage(sender: item.number, body: item.text, date: Self.parseSMSTimestamp(item.timestamp), isIncoming: true, isRead: false)
                    let age = Date().timeIntervalSince(msg.date)
                    SMSNotifier.shared.postIncomingSMS(sender: item.number, body: item.text, otp: (0...300).contains(age) ? msg.extractedOTP : nil)
                }
            }
            return true
        } catch {
            return false
        }
    }

    static func parseSMSTimestamp(_ raw: String) -> Date {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "--" else { return Date() }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: trimmed) { return d }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let d = iso.date(from: trimmed) { return d }
        return Date()
    }

    func mergeSMSThreads(stickID: String, live: [LiveSMSItem], archived: [HTTPArchivedSMS]) -> [SMSThread] {
        var dedup: [String: SMSMessage] = [:]
        var contactMap: [String: String] = [:]

        for item in archived {
            let key = item.key.isEmpty ? "\(item.number)|\(item.timestamp)|\(item.text)" : item.key
            let incoming = item.state.lowercased() != "sent"
            let date = Self.parseSMSTimestamp(item.timestamp.isEmpty ? (item.savedAt ?? "") : item.timestamp)
            let old = DeviceIdentity.digest("\(item.number)|\(item.timestamp)|\(item.text)")
            let isRead = !incoming || readSMSKeys.contains("\(stickID)|\(key)") || readSMSKeys.contains("\(stickID)|\(old)")
            dedup[key] = SMSMessage(
                sender: incoming ? item.number : "我",
                body: item.text,
                date: date,
                isIncoming: incoming,
                isRead: isRead,
                storageKey: key,
                modemSMSID: item.state == "sent" ? "" : item.id,
                sim: item.sim ?? "", delivery: item.delivery ?? ""
            )
            contactMap[key] = item.number
        }

        for item in live {
            let key = DeviceIdentity.digest("\(item.number)|\(item.timestamp)|\(item.text)")
            let incoming = item.state.lowercased() != "sent"
            let date = Self.parseSMSTimestamp(item.timestamp)
            let old = DeviceIdentity.digest("\(item.number)|\(item.timestamp)|\(item.text)")
            let isRead = !incoming || readSMSKeys.contains("\(stickID)|\(key)") || readSMSKeys.contains("\(stickID)|\(old)")
            dedup[key] = SMSMessage(
                sender: incoming ? item.number : "我",
                body: item.text,
                date: date,
                isIncoming: incoming,
                isRead: isRead,
                storageKey: key,
                modemSMSID: item.id
            )
            contactMap[key] = item.number
        }

        var grouped: [String: [SMSMessage]] = [:]
        for (key, msg) in dedup {
            let contact = contactMap[key] ?? msg.sender
            grouped[contact, default: []].append(msg)
        }
        return grouped.map { contact, msgs in
            SMSThread(
                contact: contact,
                displayName: contact,
                messages: msgs.sorted { $0.date < $1.date }
            )
        }.sorted { ($0.lastMessage?.date ?? .distantPast) > ($1.lastMessage?.date ?? .distantPast) }
    }
}
