import AppKit
import Foundation
import Observation
import SwiftUI

extension StickStore {
    func setWorkMode(_ mode: StickWorkMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "试用\(mode.rawValue)") {
                try await self.httpClient.tryMode(NetworkPlan(work: mode.apiValue), adjusting: stick.trialUntil > 0, for: id)
            }
        } else {
            updateStick(id) { s in
                s.workMode = mode
                s.hotspot.enabled = (mode == .wifiHotspot || mode == .hybrid)
                if mode == .wifiHotspot { s.usbProtocol = .adbOnly } else if s.usbProtocol == .adbOnly { s.usbProtocol = .cdcNCM }
            }
            showToast("已切换为\(mode.rawValue)")
        }
    }

    func toggleCellularData(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.dataAllowed
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启蜂窝数据" : "关闭蜂窝数据") {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setCellularData(target, for: id)
            }
        } else {
            updateStick(id) { s in s.dataEnabled = target; s.dataAllowed = target }
            showToast(target ? "蜂窝数据已开启" : "蜂窝数据已关闭")
        }
    }

    func toggleDataRoaming(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.dataRoaming
        if stick.isLiveHardware, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "允许数据漫游" : "关闭数据漫游") {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setDataRoaming(target, for: id)
            }
        } else {
            updateStick(id) { s in s.dataRoaming = target }
            showToast(target ? "已允许数据漫游" : "已关闭数据漫游")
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
                self.appendLog(to: id, level: .warn, message: "测速失败：\(error.localizedDescription)")
                self.showToast("测速失败：\(error.localizedDescription)")
            }
            self.runningSpeedTestRegion = nil
        }
    }

    func setUSBProtocol(_ proto: USBProtocolMode, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "切换 USB 为 \(proto.displayName)") {
                try await self.httpClient.switchUSB(proto, for: id)
            }
        } else {
            updateStick(id) { s in s.usbProtocol = proto }
            showToast("USB 协议已设为 \(proto.displayName)")
        }
    }

    func toggleHotspot(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.hotspot.enabled
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启 Wi-Fi 热点" : "关闭 Wi-Fi 热点") {
                try await self.httpClient.tryMode(NetworkPlan(work: target ? "hybrid" : "usb_direct"), adjusting: stick.trialUntil > 0, for: id)
            }
        } else {
            updateStick(id) { s in
                s.hotspot.enabled = target
                s.workMode = target ? .hybrid : .usbDirect
            }
            showToast(target ? "热点已开启（演示）" : "热点已关闭（演示）")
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
            runHardwareAction(stickID: id, label: "更新热点配置（\(trimmedSSID) / 信道 \(channel)）") {
                try await self.httpClient.hotspot(ssid: trimmedSSID, password: password, channel: channel, for: id)
            }
        } else {
            updateStick(id) { s in
                s.hotspot.ssid = trimmedSSID
                s.hotspot.channel = channel
                if !password.isEmpty { s.hotspot.password = password }
            }
            showToast("热点配置已保存（演示）")
        }
    }

    func applyAPN(for id: String, apn: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let trimmed = apn.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? "自动 APN" : "APN：\(trimmed)"
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "设置 \(label)") {
                await self.ensureHTTPChannel(for: id)
                try await self.httpClient.setAPN(trimmed, for: id)
            }
        } else {
            updateStick(id) { s in s.apn = trimmed.isEmpty ? "自动" : trimmed }
            showToast("已设置 \(label)")
        }
    }

    func toggleAirplaneMode(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let target = !stick.airplaneMode
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: target ? "开启飞行模式" : "关闭飞行模式") {
                try await self.httpClient.setAirplane(target, for: id)
            }
        } else {
            updateStick(id) { s in s.airplaneMode = target }
            showToast(target ? "飞行模式已开启（演示）" : "飞行模式已关闭（演示）")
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
            showToast(target ? "本地 SOCKS5 代理已启动（演示）" : "SOCKS5 代理已停止（演示）")
        }
    }

    func togglePrimaryMacRoute(for id: String) {
        updateStick(id) { stick in
            stick.preferAsMacPrimaryRoute.toggle()
        }
        showToast("已更新路由偏好（需 USB NCM 网卡就绪后生效）")
    }

    func switchSIMSlot(_ slot: Int, for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        let slotName = (slot == 1) ? "外置实体卡槽" : "板载贴片卡（中国电信 MFF2）"
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "切换 SIM 通路至「\(slotName)」并重载 ModemManager") {
                try await self.httpClient.switchSIM(slot, for: id)
            }
        } else {
            updateStick(id) { s in s.activeSIMSlot = slot }
            showToast("已切换至 \(slotName)（演示）")
        }
    }

    // MARK: - Wi-Fi STA Scanner & Client Connect

    func scanWiFiNetworks(for id: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        isScanningWiFi = true
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            appendLog(to: id, level: .info, message: "正在扫描周围 2.4 GHz Wi-Fi 信号…")
            Task { [weak self] in
                guard let self else { return }
                do {
                    let list = try await self.httpClient.scan(for: id)
                    self.scannedWiFiNetworks = list
                    self.appendLog(to: id, level: .ok, message: "扫描完成，发现 \(list.count) 个 Wi-Fi 网络")
                    self.showToast("发现 \(list.count) 个周边 Wi-Fi")
                } catch {
                    self.appendLog(to: id, level: .warn, message: "Wi-Fi 扫描失败：\(error.localizedDescription)")
                    self.showToast("扫描失败：\(error.localizedDescription)")
                }
                self.isScanningWiFi = false
            }
        } else {
            scannedWiFiNetworks = [
                ScannedWiFiNetwork(ssid: "Home-2.4G", signal: 88, security: "WPA2", channel: 6, inUse: false),
                ScannedWiFiNetwork(ssid: "Office-Guest", signal: 64, security: "WPA2", channel: 11, inUse: false),
                ScannedWiFiNetwork(ssid: "Hotel-FreeWiFi", signal: 42, security: "开放", channel: 1, inUse: false)
            ]
            isScanningWiFi = false
            showToast("已载入模拟 Wi-Fi 列表（演示）")
        }
    }

    func connectWiFiSTA(for id: String, ssid: String, password: String) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(stickID: id, label: "连接 Wi-Fi「\(ssid)」(STA 模式)") {
                try await self.httpClient.trial(NetworkPlan(standalone: "sta", ssid: ssid, password: password), for: id)
            }
        } else {
            updateStick(id) { s in
                s.wifiRole = .clientSTA
                s.connectedSTASSID = ssid
                s.hotspot.enabled = false
            }
            showToast("已连接 Wi-Fi「\(ssid)」（演示）")
        }
    }

    // MARK: - Home Split-Routing (RFC 3442 Option 121)

    func applyHomeSubnets(
        _ subnets: [String],
        mode: HomeRoutingMode,
        dnsServer: String = "",
        suffixes: [String] = [],
        for id: String
    ) {
        guard let stick = sticks.first(where: { $0.id == id }) else { return }
        if !demoModeEnabled && !macWiFiOnline && mode == .splitHomeOnly {
            showToast("Mac 未连接 Wi-Fi，当前仅可使用全部流量模式")
            return
        }
        let cleaned = subnets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains("/") && $0 != "0.0.0.0/0" }
        let cleanedSuffixes = suffixes
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let modeKey = (mode == .splitHomeOnly) ? "split" : "full"

        if stick.isLiveHardware, stick.adbSerial != nil, !demoModeEnabled {
            runHardwareAction(
                stickID: id,
                label: "应用棒内分流模式（\(mode.rawValue)，\(cleaned.count) 条回家网段）"
            ) {
                try await self.httpClient.applyHomeRoutes(subnets: cleaned, mode: modeKey, dnsServer: dnsServer, suffixes: cleanedSuffixes, for: id)
            }
        } else {
            updateStick(id) { s in
                s.homeSubnets = cleaned
                s.homeRoutingMode = mode
                s.homeDNSServer = dnsServer
                s.homeDNSSuffixes = cleanedSuffixes
            }
            showToast("已更新棒内分流模式（演示）")
        }
    }

    func saveWireGuard(config: String?, enabled: Bool?, for id: String) {
        runHardwareAction(stickID: id, label: enabled == true ? "启动 WireGuard 回家隧道" : (enabled == false ? "停止 WireGuard 隧道" : "保存 WireGuard 配置")) {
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
            showToast("已切换棒子出口为「\(mode.rawValue)」（演示）")
            return
        }
        if mode != .off && !stick.wgConfigured {
            showToast("棒内尚未导入 WireGuard 配置，请先点击「编辑配置」保存 /opt/mysticks/wg/home.conf")
            return
        }
        runHardwareAction(stickID: id, label: "切换出口为\(mode.rawValue)") {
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
                self.showToast(info.lpacInstalled ? "已刷新 eUICC 状态" : "基带 QMI 就绪，待安装 lpac")
            } catch {
                self.showToast("eUICC 查询失败：\(error.localizedDescription)")
            }
        }
    }

    func downloadEUICCProfile(activationCode: String, confirmationCode: String = "", for id: String) {
        runHardwareAction(stickID: id, label: "通过 QMI lpac 下载 eSIM Profile") {
            await self.ensureHTTPChannel(for: id)
            _ = try await self.httpClient.downloadEUICC(activationCode: activationCode, confirmationCode: confirmationCode, for: id)
        }
    }

    func applyRadioPolicy(allowedMode: String, bands: [String], for id: String) {
        let desc = bands.isEmpty ? "切换网络制式 (\(allowedMode))" : "锁定制式与频段 (\(bands.joined(separator: "/")))"
        runHardwareAction(stickID: id, label: desc) {
            await self.ensureHTTPChannel(for: id)
            try await self.httpClient.setRadioPolicy(allowedMode: allowedMode, bands: bands, for: id)
        }
    }
}
