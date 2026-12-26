import AppKit
import Foundation
import Observation
import SwiftUI

extension StickStore {
    func setWorkMode(_ mode: StickWorkMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: L("试用\(mode.rawValue)", "Try \(mode.title)")) {
                try await self.httpClient.tryMode(NetworkPlan(work: mode.apiValue), adjusting: stick.trialUntil > 0, for: id)
            }
        } else {
            updateStick(id) { s in
                s.workMode = mode
                s.hotspot.enabled = (mode == .wifiHotspot || mode == .hybrid)
                if mode == .wifiHotspot { s.usbProtocol = .adbOnly } else if s.usbProtocol == .adbOnly { s.usbProtocol = .cdcNCM }
            }
            showToast(L("已切换为\(mode.rawValue)", "Switched to \(mode.title)"))
        }
    }

    func toggleCellularData(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.dataAllowed
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? L("开启蜂窝数据", "Enable Cellular Data") : L("关闭蜂窝数据", "Disable Cellular Data")) {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setCellularData(target, for: id)
            }
        } else {
            updateStick(id) { s in s.dataEnabled = target; s.dataAllowed = target }
            showToast(target ? L("蜂窝数据已开启", "Cellular data enabled") : L("蜂窝数据已关闭", "Cellular data disabled"))
        }
    }

    func toggleDataRoaming(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.dataRoaming
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? L("允许数据漫游", "Enable Data Roaming") : L("关闭数据漫游", "Disable Data Roaming")) {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setDataRoaming(target, for: id)
            }
        } else {
            updateStick(id) { s in s.dataRoaming = target }
            showToast(target ? L("已允许数据漫游", "Data roaming enabled") : L("已关闭数据漫游", "Data roaming disabled"))
        }
    }

    func runSpeedTest(region: String, for id: String) {
        guard runningSpeedTestRegion == nil else { return }
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let isGlobal = (region == "global")
        runningSpeedTestRegion = region

        if !stick.isLiveHardware || demoModeEnabled {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                await MainActor.run {
                    guard let self else { return }
                    let mock = HTTPSpeedTestResult(
                        region: region,
                        target: isGlobal ? "Cloudflare Global" : "阿里云镜像",
                        latencyMs: isGlobal ? 168 : 42,
                        downloadMbps: isGlobal ? 18.4 : 29.6,
                        bytes: 2_097_152,
                        durationMs: 700,
                        egressMode: stick.wgEgressMode.apiValue,
                        testedAt: ""
                    )
                    if isGlobal { self.speedTestGlobal = mock } else { self.speedTestCN = mock }
                    self.runningSpeedTestRegion = nil
                }
            }
            return
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                let res = try await self.httpClient.runSpeedTest(region: region, for: id)
                if isGlobal { self.speedTestGlobal = res } else { self.speedTestCN = res }
                self.appendLog(to: id, level: .ok, message: "\(isGlobal ? "国际" : "国内")测速：\(res.target) · \(res.latencyMs) ms · \(res.downloadMbps) Mbps")
            } catch {
                self.appendLog(to: id, level: .warn, message: L("测速失败：\(error.localizedDescription)", "Speed test failed: \(L10n.translateDynamic(error.localizedDescription))"))
                self.showToast(L("测速失败：\(error.localizedDescription)", "Speed test failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
            self.runningSpeedTestRegion = nil
        }
    }

    func setUSBProtocol(_ proto: USBProtocolMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: L("切换 USB 为 \(proto.displayName)", "Switch USB to \(proto.displayName)")) {
                try await self.httpClient.switchUSB(proto, for: id)
            }
        } else {
            updateStick(id) { s in s.usbProtocol = proto }
            showToast(L("USB 协议已设为 \(proto.displayName)", "USB protocol set to \(proto.displayName)"))
        }
    }

    func toggleHotspot(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.hotspot.enabled
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? L("开启 Wi-Fi 热点", "Enable Wi-Fi Hotspot") : L("关闭 Wi-Fi 热点", "Disable Wi-Fi Hotspot")) {
                try await self.httpClient.tryMode(NetworkPlan(work: target ? "hybrid" : "usb_direct"), adjusting: stick.trialUntil > 0, for: id)
            }
        } else {
            updateStick(id) { s in
                s.hotspot.enabled = target
                s.workMode = target ? .hybrid : .usbDirect
            }
            showToast(target ? L("热点已开启（演示）", "Hotspot enabled (Demo)") : L("热点已关闭（演示）", "Hotspot disabled (Demo)"))
        }
    }

    func applyHotspotConfig(for id: String, ssid: String, password: String, channel: Int) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = HotspotRules.problem(ssid: trimmedSSID, password: password) {
            showToast(problem)
            return
        }
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: L("更新热点配置（\(trimmedSSID) / 信道 \(channel)）", "Update Hotspot (\(trimmedSSID) / Ch \(channel))")) {
                try await self.httpClient.hotspot(ssid: trimmedSSID, password: password, channel: channel, for: id)
            }
        } else {
            updateStick(id) { s in
                s.hotspot.ssid = trimmedSSID
                s.hotspot.channel = channel
                if !password.isEmpty { s.hotspot.password = password }
            }
            showToast(L("热点配置已保存（演示）", "Hotspot config saved (Demo)"))
        }
    }

    func applyAPN(for id: String, apn: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let trimmed = apn.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? L("自动 APN", "Auto APN") : "APN: \(trimmed)"
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: L("设置 \(label)", "Set \(label)")) {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setAPN(trimmed, for: id)
            }
        } else {
            updateStick(id) { s in s.apn = trimmed.isEmpty ? "自动" : trimmed }
            showToast(L("已设置 \(label)", "Applied \(label)"))
        }
    }

    func toggleAirplaneMode(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.airplaneMode
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? L("开启飞行模式", "Enable Airplane Mode") : L("关闭飞行模式", "Disable Airplane Mode")) {
                try await self.httpClient.setAirplane(target, for: id)
            }
        } else {
            updateStick(id) { s in s.airplaneMode = target }
            showToast(target ? L("飞行模式已开启（演示）", "Airplane mode on (Demo)") : L("飞行模式已关闭（演示）", "Airplane mode off (Demo)"))
        }
    }

    func toggleSOCKS5Proxy(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.socks5Running
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            guard let serial = stick.adbSerial else { return }
            guard let slot = DeviceRegistry().slot(for: id) else { return }
            let port = 10808 + slot
            runHardwareAction(stickID: id, label: "SOCKS5 · \(port)") {
                try await self.httpClient.setSOCKS5(enabled: target, for: id)
                try await self.bridge.forwardProxy(serial: serial, port: port, enabled: target)
            }
        } else {
            updateStick(id) { s in s.socks5Running = target }
            showToast(target ? L("本地 SOCKS5 代理已启动（演示）", "SOCKS5 proxy started (Demo)") : L("SOCKS5 代理已停止（演示）", "SOCKS5 proxy stopped (Demo)"))
        }
    }

    func togglePrimaryMacRoute(for id: String) {
        updateStick(id) { stick in
            stick.preferAsMacPrimaryRoute.toggle()
        }
        showToast(L("已更新路由偏好（需 USB NCM 网卡就绪后生效）", "Updated route preference (applies when USB NCM is ready)"))
    }

    func switchSIMSlot(_ slot: Int, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let slotName = (slot == 1) ? L("外置实体卡槽", "External SIM Slot") : L("板载贴片卡（MFF2）", "Onboard eSIM (MFF2)")
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: L("切换 SIM 通路至「\(slotName)」并重载 ModemManager", "Switch SIM to \(slotName)")) {
                try await self.httpClient.switchSIM(slot, for: id)
            }
        } else {
            updateStick(id) { s in s.activeSIMSlot = slot }
            showToast(L("已切换至 \(slotName)（演示）", "Switched to \(slotName) (Demo)"))
        }
    }

    // MARK: - Wi-Fi STA Scanner & Client Connect

    func scanWiFiNetworks(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        isScanningWiFi = true
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            appendLog(to: id, level: .info, message: L("正在扫描周围 2.4 GHz Wi-Fi 信号…", "Scanning nearby 2.4 GHz Wi-Fi networks…"))
            Task { [weak self] in
                guard let self else { return }
                do {
                    let list = try await self.httpClient.scan(for: id)
                    self.scannedWiFiNetworks = list
                    self.appendLog(to: id, level: .ok, message: L("扫描完成，发现 \(list.count) 个 Wi-Fi 网络", "Scan complete: \(list.count) Wi-Fi networks found"))
                    self.showToast(L("发现 \(list.count) 个周边 Wi-Fi", "Found \(list.count) Wi-Fi networks"))
                } catch {
                    self.appendLog(to: id, level: .warn, message: L("Wi-Fi 扫描失败：\(error.localizedDescription)", "Wi-Fi scan failed: \(L10n.translateDynamic(error.localizedDescription))"))
                    self.showToast(L("扫描失败：\(error.localizedDescription)", "Scan failed: \(L10n.translateDynamic(error.localizedDescription))"))
                }
                self.isScanningWiFi = false
            }
        } else {
            scannedWiFiNetworks = [
                ScannedWiFiNetwork(ssid: "Home-2.4G", signal: 88, security: "WPA2", channel: 6, inUse: false),
                ScannedWiFiNetwork(ssid: "Office-Guest", signal: 64, security: "WPA2", channel: 11, inUse: false),
                ScannedWiFiNetwork(ssid: "Hotel-FreeWiFi", signal: 42, security: L("开放", "Open"), channel: 1, inUse: false)
            ]
            isScanningWiFi = false
            showToast(L("已载入模拟 Wi-Fi 列表（演示）", "Loaded sample Wi-Fi list (Demo)"))
        }
    }

    func connectWiFiSTA(for id: String, ssid: String, password: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: L("连接 Wi-Fi「\(ssid)」(STA 模式)", "Join Wi-Fi \"\(ssid)\" (STA)")) {
                try await self.httpClient.trial(NetworkPlan(standalone: "sta", ssid: ssid, password: password), for: id)
            }
        } else {
            updateStick(id) { s in
                s.wifiRole = .clientSTA
                s.connectedSTASSID = ssid
                s.hotspot.enabled = false
            }
            showToast(L("已连接 Wi-Fi「\(ssid)」（演示）", "Connected to \"\(ssid)\" (Demo)"))
        }
    }

    // MARK: - Home Split-Routing (RFC 3442 Option 121)

    /// Verifies real default-stack HTTPS reachability after Full 4G -> Split when a Clash/VPN TUN
    /// is active (or Wi-Fi may have flapped), preventing any silent blackhole by rolling back cleanly.
    func verifySplitInternetUnderTUN(
        stickID id: String,
        stickLabel: String,
        wifiIface: String,
        latest: PathReport
    ) async throws {
        try await Task.sleep(for: .milliseconds(1500))
        var defaultOnline = await self.inspector.probeDefaultStackInternet()
        if !defaultOnline {
            try await Task.sleep(for: .seconds(2))
            defaultOnline = await self.inspector.probeDefaultStackInternet()
        }
        guard !defaultOnline else { return }
        let wifiDirect = wifiIface.isEmpty ? .unreachable : await self.inspector.probeWiFiInternet(interface: wifiIface)
        if wifiDirect == .ok && latest.virtualRoute {
            let alert = RouteCoordinator.tunBlackholeAlert(stickLabel: stickLabel)
            await MainActor.run {
                self.assistantNote = alert.body
                if self.smartAlertsEnabled {
                    SMSNotifier.shared.postSmartAlert(
                        id: "mysticks.tun.blackhole.\(id)",
                        title: alert.title,
                        body: alert.body
                    )
                }
            }
            throw ADBError.commandFailed(L(
                "Wi-Fi 已通，但本机 Clash/VPN TUN 仍绑定 USB 网卡，已自动回退 4G 保网；请先在 Clash Verge 关/开一次 TUN 模式后再切回「仅内网分流」",
                "Wi-Fi is online, but Clash/VPN TUN stayed bound to USB NIC; rolled back to Full 4G. Toggle TUN off/on in Clash Verge, then retry Split."
            ))
        }
        let msg = L(
            "酒店/当前 Wi-Fi 刚刚掉线或外网不通，已自动回退至 4G 全部流量保持不断网",
            "Wi-Fi lost internet during Split transition; rolled back to Full 4G to stay online"
        )
        await MainActor.run { self.assistantNote = msg }
        throw ADBError.commandFailed(msg)
    }

    /// One-click verified switch between Full 4G and Split (Home Only), automatically verifying macOS DHCP/routing
    /// and confirming the trial so it never silently rolls back after 90 seconds.
    func switchMacRoutingMode(_ mode: HomeRoutingMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if !demoModeEnabled && !macWiFiAssociated && mode == .splitHomeOnly {
            showToast(L("Mac 未连接 Wi-Fi，当前仅可使用全部流量模式", "Mac Wi-Fi is offline; only Full 4G mode is available"))
            return
        }
        let full = (mode == .full4GAndHome)
        routes.clearTUNRestoreBackoff()
        guard stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled else {
            updateStick(id) { $0.homeRoutingMode = mode }
            showToast(L("已切换为\(mode.rawValue)（演示）", "Switched to \(mode.title) (Demo)"))
            return
        }
        let target = PathReport.homeTarget(stick.homeDNSServer, stick.homeSubnets)
        let managementIP = stick.managementIP
        let wifiIface = macWiFiInterface
        let stickLabel = stick.label
        let shouldBounceClashTUN = !full && clashTUNSyncEnabled && (clashEnv.detected || stick.paths.virtualRoute)
        let shouldFlushZombies = clashTUNSyncEnabled && clashAutoFlushConnections && (clashEnv.detected || stick.paths.virtualRoute)
        let preserveSubnets = stick.homeSubnets + (managementIP.isEmpty ? [] : ["\(managementIP)/32"])
        let preserveDomains = stick.homeDNSSuffixes
        let clashURL = clashControllerURL
        let clashSecret = clashControllerSecret
        let label = full ? L("切换为 4G 全部流量", "Switch to Full 4G") : L("切回仅内网分流", "Switch to Split (Home Only)")
        runHardwareAction(stickID: id, label: label) {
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
                try await self.httpClient.trial(NetworkPlan(route: full ? "full" : "split"), for: id)
            } catch {
                await restoreTUNIfNeeded()
                throw error
            }
            do {
                var verified = false
                var latest = await self.inspector.measure(usb: managementIP, target: target)
                for _ in 0..<12 {
                    try await Task.sleep(for: .seconds(2))
                    latest = await self.inspector.measure(usb: managementIP, target: target)
                    if RouteCoordinator.routeMatches(latest, full: full, requirePhysicalDefault: false) {
                        verified = true
                        break
                    }
                }
                guard verified else {
                    throw ADBError.commandFailed(L("Mac USB 网卡未获取到新路由，已自动回退", "Mac USB NIC did not receive the new DHCP route; rolled back"))
                }
                await restoreTUNIfNeeded()
                if !full {
                    latest = await self.inspector.measure(usb: managementIP, target: target)
                    try await self.verifySplitInternetUnderTUN(stickID: id, stickLabel: stickLabel, wifiIface: wifiIface, latest: latest)
                }
                // Re-establish ADB port forward (full -> split performs a 2s software UDC replug so Clash TUN releases en8).
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.trial(NetworkPlan(action: "confirm"), for: id)
                if shouldFlushZombies {
                    _ = await ClashTUNCoordinator.flushPublicConnections(
                        preserveSubnets: preserveSubnets,
                        preserveDomains: preserveDomains,
                        baseURL: clashURL,
                        secret: clashSecret
                    )
                }
                await MainActor.run {
                    self.updateStick(id) {
                        $0.homeRoutingMode = mode
                        $0.paths = latest
                        $0.trialUntil = 0
                    }
                }
            } catch {
                await self.ensureHTTPChannel(for: id)
                try? await self.httpClient.trial(NetworkPlan(action: "rollback"), for: id)
                await restoreTUNIfNeeded()
                throw error
            }
        }
    }

    func applyHomeSubnets(
        _ subnets: [String],
        mode: HomeRoutingMode,
        dnsServer: String = "",
        suffixes: [String] = [],
        for id: String
    ) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if !demoModeEnabled && !macWiFiAssociated && mode == .splitHomeOnly {
            showToast(L("Mac 未连接 Wi-Fi，当前仅可使用全部流量模式", "Mac Wi-Fi is offline; only Full 4G mode is available"))
            return
        }
        let cleaned = subnets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains("/") && $0 != "0.0.0.0/0" }
        let cleanedSuffixes = suffixes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let modeKey = (mode == .splitHomeOnly) ? "split" : "full"
        let full = (mode == .full4GAndHome)
        let target = PathReport.homeTarget(dnsServer, cleaned)
        let managementIP = stick.managementIP
        let wifiIface = macWiFiInterface
        let stickLabel = stick.label
        let shouldBounceClashTUN = !full && clashTUNSyncEnabled && (clashEnv.detected || stick.paths.virtualRoute)
        let shouldFlushZombies = clashTUNSyncEnabled && clashAutoFlushConnections && (clashEnv.detected || stick.paths.virtualRoute)
        let preserveSubnets = cleaned + (managementIP.isEmpty ? [] : ["\(managementIP)/32"])
        let clashURL = clashControllerURL
        let clashSecret = clashControllerSecret
        routes.clearTUNRestoreBackoff()

        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(
                stickID: id,
                label: L("应用棒内分流模式（\(mode.rawValue)，\(cleaned.count) 条回家网段）", "Apply Routing (\(mode.title), \(cleaned.count) subnets)")
            ) {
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
                    try await self.httpClient.applyHomeRoutes(subnets: cleaned, mode: modeKey, dnsServer: dnsServer, suffixes: cleanedSuffixes, for: id)
                } catch {
                    await restoreTUNIfNeeded()
                    throw error
                }
                do {
                    var verified = false
                    var latest = await self.inspector.measure(usb: managementIP, target: target)
                    for _ in 0..<12 {
                        try await Task.sleep(for: .seconds(2))
                        latest = await self.inspector.measure(usb: managementIP, target: target)
                        let dhcpOK = full ? (latest.physicalDefaultIsUSB || latest.usbHasDefaultLease) : (!latest.physicalDefaultIsUSB && !latest.usbHasDefaultLease)
                        let homeOK = target.isEmpty || latest.viaUSB
                        if dhcpOK && homeOK {
                            verified = true
                            break
                        }
                    }
                    guard verified else {
                        throw ADBError.commandFailed(L("Mac USB 网卡未通过路由验证，已自动回退", "Mac USB route verification failed; rolled back"))
                    }
                    await restoreTUNIfNeeded()
                    if !full {
                        latest = await self.inspector.measure(usb: managementIP, target: target)
                        try await self.verifySplitInternetUnderTUN(stickID: id, stickLabel: stickLabel, wifiIface: wifiIface, latest: latest)
                    }
                    await self.ensureHTTPChannel(for: id)
                    try await self.httpClient.trial(NetworkPlan(action: "confirm"), for: id)
                    if shouldFlushZombies {
                        _ = await ClashTUNCoordinator.flushPublicConnections(
                            preserveSubnets: preserveSubnets,
                            preserveDomains: cleanedSuffixes,
                            baseURL: clashURL,
                            secret: clashSecret
                        )
                    }
                    await MainActor.run {
                        self.updateStick(id) {
                            $0.homeSubnets = cleaned
                            $0.homeRoutingMode = mode
                            $0.homeDNSServer = dnsServer
                            $0.homeDNSSuffixes = cleanedSuffixes
                            $0.paths = latest
                            $0.trialUntil = 0
                        }
                    }
                } catch {
                    await self.ensureHTTPChannel(for: id)
                    try? await self.httpClient.trial(NetworkPlan(action: "rollback"), for: id)
                    await restoreTUNIfNeeded()
                    throw error
                }
            }
        } else {
            updateStick(id) { s in
                s.homeSubnets = cleaned
                s.homeRoutingMode = mode
                s.homeDNSServer = dnsServer
                s.homeDNSSuffixes = cleanedSuffixes
            }
            showToast(L("已更新棒内分流模式（演示）", "Updated split routing (Demo)"))
        }
    }

    func saveWireGuard(config: String?, enabled: Bool?, for id: String) {
        runHardwareAction(stickID: id, label: enabled == true ? L("启动 WireGuard 回家隧道", "Start WireGuard Tunnel") : (enabled == false ? L("停止 WireGuard 隧道", "Stop WireGuard Tunnel") : L("保存 WireGuard 配置", "Save WireGuard Config"))) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.saveWireGuard(config: config, enabled: enabled, for: id)
        }
    }

    func setWireGuardEgressMode(_ mode: WireGuardEgressMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if !stick.isLiveHardware || demoModeEnabled {
            updateStick(id) { s in
                s.wgEgressMode = mode
                s.wgActive = (mode != .off)
            }
            showToast(L("已切换棒子出口为「\(mode.rawValue)」（演示）", "Switched egress to \(mode.shortLabel) (Demo)"))
            return
        }
        if mode != .off && !stick.wgConfigured {
            showToast(L("棒内尚未导入 WireGuard 配置，请先点击「配置」保存 /opt/mysticks/wg/home.conf", "No WireGuard config yet; click Configure to save /opt/mysticks/wg/home.conf"))
            return
        }
        runHardwareAction(stickID: id, label: L("切换出口为\(mode.rawValue)", "Switch WireGuard to \(mode.shortLabel)")) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.tryMode(NetworkPlan(wg: mode.apiValue), adjusting: stick.trialUntil > 0, for: id)
        }
    }

    func refreshEUICCInfo(for id: String) {
        guard !demoModeEnabled else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                await self.ensureHTTPChannel(for: id)
                let info = try await self.httpClient.fetchEUICCInfo(for: id)
                self.updateStick(id) { s in
                    s.lpacInstalled = info.lpacInstalled
                    s.euiccMessage = info.message
                }
                self.showToast(info.lpacInstalled ? L("已刷新 eUICC 状态", "eUICC status refreshed") : L("基带 QMI 就绪，待安装 lpac", "QMI ready; install lpac on stick"))
            } catch {
                self.showToast(L("eUICC 查询失败：\(error.localizedDescription)", "eUICC probe failed: \(L10n.translateDynamic(error.localizedDescription))"))
            }
        }
    }

    func downloadEUICCProfile(activationCode: String, confirmationCode: String = "", for id: String) {
        runHardwareAction(stickID: id, label: L("通过 QMI lpac 下载 eSIM Profile", "Download eSIM Profile via QMI lpac")) {
            await self.ensureHTTPChannel(for: id)
            _ = try await self.httpClient.downloadEUICC(activationCode: activationCode, confirmationCode: confirmationCode, for: id)
        }
    }

    func applyRadioPolicy(allowedMode: String, bands: [String], for id: String) {
        let desc = bands.isEmpty
            ? L("切换网络制式 (\(allowedMode))", "Set Radio Mode (\(allowedMode))")
            : L("锁定制式与频段 (\(bands.joined(separator: "/")))", "Set LTE Bands (\(bands.joined(separator: "/")))")
        runHardwareAction(stickID: id, label: desc) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setRadioPolicy(allowedMode: allowedMode, bands: bands, for: id)
        }
    }
}
