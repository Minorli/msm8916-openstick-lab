import Foundation

struct ADBDeviceSummary: Sendable, Hashable {
    let serial: String
    let state: String
    let model: String
}

struct LiveStickSnapshot: Sendable {
    let serial: String
    let boardID: String
    let hostname: String
    let label: String
    let kernel: String
    let osName: String
    let uptimeSeconds: Int
    let cpuMHz: Int
    let memTotalMB: Int
    let memUsedMB: Int
    let diskSummary: String
    let activeUSBFunctions: [String]
    let detectedUSBProtocol: USBProtocolMode
    let usbIP: String
    let wifiIP: String
    let wwanIP: String
    let rxBytesTotal: UInt64
    let txBytesTotal: UInt64
    let wifiEnabled: Bool
    let wifiRole: WiFiRadioRole
    let connectedSTASSID: String
    let wifiSSID: String
    let wifiChannel: Int
    let wifiClients: [ConnectedClient]
    let apn: String
    let activeSIMSlot: Int       // 1 = external physical slot, 2 = onboard MFF2 chip
    let supportsSIMSwitch: Bool
    let homeSubnets: [String]
    let homeRoutingMode: HomeRoutingMode
    let vpnStatusSummary: String
    let modemState: String
    let modemFailedReason: String
    let modemRevision: String
    let operatorName: String
    let registrationState: String
    let accessTech: String
    let signalPercent: Int
    let supportedBands: [String]
    let voiceEmergencyOnly: Bool
    let hasSoundCard: Bool
    let smsItems: [LiveSMSItem]
    let activeCalls: [String]
    let socks5Running: Bool
    let installedAgentManifest: AgentManifest?
    let agentDisabled: Bool
    let agentServiceActive: Bool
    let agentDiskBinarySHA: String
    let agentRunningVersion: String
    let agentRunningHealthSHA: String
}

struct LiveSMSItem: Sendable, Hashable {
    let id: String
    let number: String
    let text: String
    let timestamp: String
    let state: String
}

enum DiagnosticPreset: String, CaseIterable, Identifiable, Sendable {
    case gadgetStatus = "USB Gadget 状态 (configfs)"
    case modemSummary = "ModemManager 状态"
    case qmiServices = "QMI 服务版本"
    case qmiRoutes = "QMI 短信路由 (WMS)"
    case qmiVoice = "QMI 语音配置 (VOICE)"
    case networkRoutes = "棒内路由与 DHCP Option 121"
    case macHardwarePorts = "macOS 硬件网卡与路由表"

    var id: String { rawValue }
}

enum ADBError: LocalizedError {
    case adbNotFound
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .adbNotFound:
            return "未找到 adb 命令（请确认已安装 Android Platform-Tools）"
        case .commandFailed(let detail):
            return detail.isEmpty ? "ADB 命令执行失败" : detail
        }
    }
}

actor ADBStickBridge {
    private let option121ConfPath = "/etc/NetworkManager/dnsmasq-shared.d/mysticks-home-routes.conf"

    nonisolated func findADBPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "\(home)/.local/bin/adb",
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "/usr/bin/adb",
            "\(home)/Library/Android/sdk/platform-tools/adb"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                let candidate = "\(dir)/adb"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    private func usbDevices() throws -> [ADBDeviceSummary] {
        let out = try runLocal(executable: try requireADB(), arguments: ["devices", "-l"], timeout: 5)
        return DeviceRegistry.usbDevices(out)
    }

    func listDevices() async throws -> [ADBDeviceSummary] {
        let registry = DeviceRegistry()
        return try usbDevices().filter { registry.id(for: $0.serial) != nil }
    }

    func unpairedDevices() throws -> [ADBDeviceSummary] {
        let registry = DeviceRegistry()
        return try usbDevices().filter { registry.id(for: $0.serial) == nil }
    }

    private func identity(_ serial: String) throws -> (label: String, board: String) {
        guard try usbDevices().contains(where: { $0.serial == serial }) else {
            throw ADBError.commandFailed("请仅连接一台具有该序列号的 USB 设备")
        }
        let command = #"""
        grep -aqi ufi /sys/firmware/devicetree/base/model && [ "$(uname -m)" = aarch64 ] &&
        hostname && cat /sys/block/mmcblk0/device/serial && echo VERIFIED
        """#
        let values = lines(try runADB(serial: serial, shellCommand: command, timeout: 5))
        guard values.count == 3, values[2] == "VERIFIED", DeviceRegistry.validBoard(values[1]) else {
            throw ADBError.commandFailed("无法确认 UFI 板型、arm64 架构和 eMMC 板号")
        }
        return (extractLabel(from: values[0], fallback: serial), values[1])
    }

    func pairingCandidate(_ serial: String) throws -> PairedStick {
        let target = try identity(serial)
        return try DeviceRegistry().candidate(serial: serial, label: target.label, boardID: target.board)
    }

    func pair(_ item: PairedStick) throws {
        guard try pairingCandidate(item.serial) == item else { throw ADBError.commandFailed("目标已变更，请重新核验") }
        var registry = DeviceRegistry()
        try registry.save(item)
    }

    func forget(_ item: PairedStick) throws {
        var registry = DeviceRegistry()
        guard registry.records.contains(item) else { return }
        try registry.forget(item)
        if let adb = findADBPath() {
            for port in [17917 + item.slot, 10808 + item.slot] {
                _ = try? runLocal(executable: adb, arguments: ["-s", item.serial, "forward", "--remove", "tcp:\(port)"], timeout: 4)
            }
        }
    }

    func fetchMacServiceOrder() async -> [MacServiceOrderItem] {
        guard let out = try? runLocal(executable: "/usr/sbin/networksetup", arguments: ["-listnetworkserviceorder"], timeout: 4) else {
            return []
        }
        var items: [MacServiceOrderItem] = []
        let lines = out.components(separatedBy: "\n")
        var idx = 0
        while idx < lines.count {
            let line = lines[idx].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("("), let closeParen = line.firstIndex(of: ")") {
                let numStr = String(line[line.index(after: line.startIndex)..<closeParen])
                let name = String(line[line.index(after: closeParen)...]).trimmingCharacters(in: .whitespaces)
                var device = ""
                if idx + 1 < lines.count {
                    let next = lines[idx + 1]
                    if let devRange = next.range(of: "Device: ") {
                        let tail = next[devRange.upperBound...]
                        device = tail.components(separatedBy: ")").first?.trimmingCharacters(in: .whitespaces) ?? ""
                    }
                }
                if let order = Int(numStr) {
                    let lower = name.lowercased()
                    let isWiFi = lower.contains("wi-fi") || lower.contains("wifi")
                    let isUSB = lower.contains("usb") || lower.contains("ncm") || lower.contains("cdc") || lower.contains("ecm") || lower.contains("handsome") || lower.contains("openstick")
                    items.append(MacServiceOrderItem(order: order, serviceName: name, device: device, isWiFi: isWiFi, isUSBStick: isUSB))
                }
            }
            idx += 1
        }
        return items
    }

    func probeStick(serial: String) async throws -> LiveStickSnapshot {
        let registry = DeviceRegistry()
        guard let id = registry.id(for: serial) else { throw ADBError.commandFailed("设备尚未配对") }
        // A factory serial can be reused. Check the board before a full telemetry read.
        if id.hasPrefix("usb-") {
            let target = try identity(serial)
            guard registry.verifiedID(serial: serial, label: target.label, boardID: target.board) == id else {
                throw ADBError.commandFailed("配对板号不匹配")
            }
        }
        let script = #"""
export LC_ALL=C.UTF-8
grep -aqi ufi /sys/firmware/devicetree/base/model && [ "$(uname -m)" = aarch64 ] && echo "@@VERIFIED@@" && echo yes
echo "@@HOST@@"
hostname 2>/dev/null || echo unknown
echo "@@BOARDID@@"
cat /sys/block/mmcblk0/device/serial 2>/dev/null || cat /sys/class/net/wlan0/address 2>/dev/null || echo unknown
echo "@@KERNEL@@"
uname -srm 2>/dev/null || echo unknown
echo "@@OS@@"
sed -n 's/^PRETTY_NAME="\?\([^"]*\)"\?$/\1/p' /etc/os-release 2>/dev/null | head -n 1
echo "@@UPTIME@@"
cut -d. -f1 /proc/uptime 2>/dev/null || echo 0
echo "@@CPU@@"
cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo 0
echo "@@MEM@@"
free -m 2>/dev/null | awk '/^Mem:/{print $2" "$3}'
echo "@@DISK@@"
df -h / 2>/dev/null | awk 'NR==2{print $3" / "$2" ("$5")"}'
echo "@@GADGET@@"
for f in /sys/kernel/config/usb_gadget/*/configs/*/*; do
  [ -L "$f" ] && basename "$(readlink "$f")"
done
echo "@@IP@@"
ip -br addr 2>/dev/null
echo "@@STATS@@"
for iface in usb0 wlan0 wwan0; do
  if [ -d "/sys/class/net/$iface/statistics" ]; then
    printf "%s %s %s\n" "$iface" "$(cat /sys/class/net/$iface/statistics/rx_bytes 2>/dev/null || echo 0)" "$(cat /sys/class/net/$iface/statistics/tx_bytes 2>/dev/null || echo 0)"
  fi
done
echo "@@WIFI@@"
nmcli -c no -t -f DEVICE,STATE,CONNECTION dev status 2>/dev/null | grep '^wlan0:' || true
nmcli -c no -t -f 802-11-wireless.ssid,802-11-wireless.channel con show WIFI 2>/dev/null || true
echo "@@LEASES@@"
cat /var/lib/NetworkManager/dnsmasq-wlan0.leases 2>/dev/null || true
echo "@@NEIGH@@"
ip neigh show dev wlan0 2>/dev/null || true
echo "@@APN@@"
nmcli -c no -t -f gsm.apn con show modem 2>/dev/null || true
echo "@@SIMGPIO@@"
if [ -r /sys/class/leds/sim:sel/brightness ] && [ -r /sys/class/leds/sim:sel2/brightness ]; then
  printf "en=%s sel=%s en2=%s sel2=%s\n" \
    "$(cat /sys/class/leds/sim:en/brightness 2>/dev/null || echo 0)" \
    "$(cat /sys/class/leds/sim:sel/brightness 2>/dev/null || echo 1)" \
    "$(cat /sys/class/leds/sim:en2/brightness 2>/dev/null || echo 0)" \
    "$(cat /sys/class/leds/sim:sel2/brightness 2>/dev/null || echo 0)"
fi
echo "@@HOMEROUTES@@"
cat /etc/NetworkManager/dnsmasq-shared.d/mysticks-home-routes.conf 2>/dev/null || true
echo "@@VPN@@"
if command -v tailscale >/dev/null 2>&1; then
  tailscale status --peers=false 2>/dev/null | head -n 1 || echo "tailscale: installed"
elif command -v wg >/dev/null 2>&1; then
  wg show interfaces 2>/dev/null | sed 's/^/wg: /' || echo "wg: installed"
else
  echo "内核支持 WireGuard/TUN（未安装客户端）"
fi
echo "@@MODEM@@"
mmcli -m any -K 2>/dev/null | grep -E '^modem\.(generic\.(state|state-failed-reason|revision|signal-quality\.value|access-technologies\.value\[1\]|supported-bands\.value\[[0-9]+\])|3gpp\.(operator-name|registration-state))' || true
echo "@@VOICE@@"
mmcli -m any --voice-status -K 2>/dev/null | grep '^modem\.voice\.emergency-only' || true
echo "@@ASOUND@@"
cat /proc/asound/cards 2>/dev/null || true
echo "@@SOCKS@@"
if [ -f /tmp/mysticks_socks5.pid ] && kill -0 "$(cat /tmp/mysticks_socks5.pid 2>/dev/null)" 2>/dev/null; then
  echo running
else
  echo stopped
fi
echo "@@AGENTMANIFEST@@"
cat /opt/mysticks/manifest.json 2>/dev/null || true
echo "@@AGENTACTIVE@@"
systemctl is-active mysticks-agent.service 2>/dev/null || echo inactive
echo "@@DISABLED@@"
if [ -e /opt/mysticks/.agent-disabled ]; then echo yes; fi
echo "@@AGENTDISKSHA@@"
sha256sum /opt/mysticks/bin/stickd 2>/dev/null | awk '{print $1}' || true
echo "@@AGENTHEALTHSHA@@"
python3 -c "import urllib.request,json; h=json.load(urllib.request.urlopen('http://127.0.0.1:17917/healthz',timeout=2));print(h['sha256']);print('@@AGENTVERSION@@');print(h['agent_version'])" 2>/dev/null || true
echo "@@END@@"
"""#
        let raw = try runADB(serial: serial, shellCommand: script, timeout: 8)
        let sections = parseSections(raw)

        let hostname = firstLine(sections["HOST"]) ?? "openstick"
        let boardID = firstLine(sections["BOARDID"]) ?? serial
        let remoteLabel = extractLabel(from: hostname, fallback: serial)
        guard firstLine(sections["VERIFIED"]) == "yes",
              let label = registry.verifiedID(serial: serial, label: remoteLabel, boardID: boardID), label == id else {
            throw ADBError.commandFailed("板型、USB 序列号或板号未通过核验")
        }
        let kernel = firstLine(sections["KERNEL"]) ?? "Linux"
        let osName = firstLine(sections["OS"]) ?? "Debian Linux"
        let uptime = Int(firstLine(sections["UPTIME"]) ?? "0") ?? 0
        let cpuKhz = Int(firstLine(sections["CPU"]) ?? "0") ?? 0
        let memParts = (firstLine(sections["MEM"]) ?? "0 0").split(separator: " ")
        let memTotal = memParts.count > 0 ? (Int(memParts[0]) ?? 0) : 0
        let memUsed = memParts.count > 1 ? (Int(memParts[1]) ?? 0) : 0
        let diskSummary = firstLine(sections["DISK"]) ?? "—"

        let funcs = lines(sections["GADGET"])
        let usbProto: USBProtocolMode
        if funcs.contains(where: { $0.contains("ncm") }) {
            usbProto = .cdcNCM
        } else if funcs.contains(where: { $0.contains("ecm") }) {
            usbProto = .cdcECM
        } else if funcs.contains(where: { $0.contains("rndis") }) {
            usbProto = .rndis
        } else {
            usbProto = .adbOnly
        }

        var usbIP = "—"
        var wifiIP = "—"
        var wwanIP = "—"
        for line in lines(sections["IP"]) {
            let cols = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard cols.count >= 3 else { continue }
            let ipv4 = cols.dropFirst(2).first(where: { $0.contains(".") })?.components(separatedBy: "/").first ?? "—"
            if cols[0] == "usb0" { usbIP = ipv4 }
            if cols[0] == "wlan0" { wifiIP = ipv4 }
            if cols[0] == "wwan0" { wwanIP = ipv4 }
        }

        var rxTotal: UInt64 = 0
        var txTotal: UInt64 = 0
        for line in lines(sections["STATS"]) {
            let cols = line.split(whereSeparator: \.isWhitespace)
            if cols.count == 3 {
                rxTotal &+= UInt64(cols[1]) ?? 0
                txTotal &+= UInt64(cols[2]) ?? 0
            }
        }

        var wifiEnabled = false
        var wifiRole: WiFiRadioRole = .off
        var connectedSTASSID = ""
        var wifiSSID = "4G-WIFI"
        var wifiChannel = 4

        for line in lines(sections["WIFI"]) {
            if line.hasPrefix("wlan0:") {
                let parts = line.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                let state = parts.count > 1 ? parts[1] : ""
                let conName = parts.count > 2 ? parts[2] : ""
                if state == "connected" {
                    if conName == "WIFI" {
                        wifiEnabled = true
                        wifiRole = .hotspotAP
                    } else if !conName.isEmpty {
                        wifiEnabled = false
                        wifiRole = .clientSTA
                        connectedSTASSID = conName
                    }
                }
            } else if line.hasPrefix("802-11-wireless.ssid:") {
                let v = line.replacingOccurrences(of: "802-11-wireless.ssid:", with: "")
                if !v.isEmpty { wifiSSID = v }
            } else if line.hasPrefix("802-11-wireless.channel:") {
                let v = line.replacingOccurrences(of: "802-11-wireless.channel:", with: "")
                if let ch = Int(v), ch > 0 { wifiChannel = ch }
            }
        }

        // Parse connected hotspot clients from dnsmasq leases + ARP
        var clients: [ConnectedClient] = []
        var seenIPs = Set<String>()
        for line in lines(sections["LEASES"]) {
            // Format: <expiry> <mac> <ip> <hostname> <clientid>
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count >= 4 {
                let ip = parts[2]
                let host = parts[3] == "*" ? parts[1] : parts[3]
                if seenIPs.insert(ip).inserted {
                    clients.append(ConnectedClient(name: host, ipAddress: ip, signalRSSI: 0))
                }
            }
        }
        for line in lines(sections["NEIGH"]) {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count >= 4, parts[0].contains("."), !line.contains("FAILED"), !seenIPs.contains(parts[0]) {
                seenIPs.insert(parts[0])
                let mac = parts.firstIndex(of: "lladdr").flatMap { $0 + 1 < parts.count ? parts[$0 + 1] : nil } ?? parts[0]
                clients.append(ConnectedClient(name: mac, ipAddress: parts[0], signalRSSI: 0))
            }
        }

        var apn = "未配置"
        if let apnLine = lines(sections["APN"]).first(where: { $0.hasPrefix("gsm.apn:") }) {
            let val = apnLine.replacingOccurrences(of: "gsm.apn:", with: "").trimmingCharacters(in: .whitespaces)
            if !val.isEmpty { apn = val }
        }

        // Parse SIM MUX GPIO state (en=0 sel2=0 -> External physical slot 1; en=0 sel2=1 -> Onboard MFF2 slot 2)
        let simGpioLine = firstLine(sections["SIMGPIO"]) ?? ""
        let supportsSIMSwitch = !simGpioLine.isEmpty
        let activeSIMSlot: Int = simGpioLine.contains("sel2=1") ? 2 : 1

        // Parse Option 121 home subnets & mode from mysticks-home-routes.conf
        var homeSubnets: [String] = []
        var routingMode: HomeRoutingMode = .full4GAndHome
        let homeRouteLines = lines(sections["HOMEROUTES"])
        if homeRouteLines.contains(where: { $0 == "dhcp-option=usb0,3" }) {
            routingMode = .splitHomeOnly
        }
        for line in homeRouteLines where line.hasPrefix("dhcp-option=") && line.contains(",121,") {
            if let range = line.range(of: ",121,") {
                let tokens = line[range.upperBound...].split(separator: ",").map(String.init)
                var i = 0
                while i + 1 < tokens.count {
                    let cidr = tokens[i]
                    if cidr != "0.0.0.0/0" && cidr.contains("/") {
                        homeSubnets.append(cidr)
                    }
                    i += 2
                }
            }
        }

        let vpnStatusSummary = firstLine(sections["VPN"]) ?? "未配置"

        var modemState = "unknown"
        var modemFailed = ""
        var modemRev = "待查"
        var operatorName = ""
        var regState = ""
        var accessTech = ""
        var signalPct = 0
        var bands: [String] = []

        for line in lines(sections["MODEM"]) {
            guard let sep = line.firstIndex(of: ":") else { continue }
            let key = line[..<sep].trimmingCharacters(in: .whitespaces)
            let val = line[line.index(after: sep)...].trimmingCharacters(in: .whitespaces)
            if val == "--" { continue }
            if key == "modem.generic.state" { modemState = val }
            else if key == "modem.generic.state-failed-reason" { modemFailed = val }
            else if key == "modem.generic.revision" { modemRev = val.components(separatedBy: "  ").first ?? val }
            else if key == "modem.3gpp.operator-name" { operatorName = val }
            else if key == "modem.3gpp.registration-state" { regState = val }
            else if key.hasPrefix("modem.generic.access-technologies.value") { accessTech = val.uppercased() }
            else if key == "modem.generic.signal-quality.value" { signalPct = Int(val) ?? 0 }
            else if key.hasPrefix("modem.generic.supported-bands.value"), val.hasPrefix("eutran-") {
                let b = val.replacingOccurrences(of: "eutran-", with: "B")
                if !bands.contains(b) { bands.append(b) }
            }
        }

        let voiceEmergencyOnly = lines(sections["VOICE"]).first?.contains("yes") ?? true
        let asoundText = sections["ASOUND"] ?? ""
        let hasSoundCard = !asoundText.isEmpty && !asoundText.contains("no soundcards")
        let socksRunning = (firstLine(sections["SOCKS"]) ?? "") == "running"
        let agentServiceActive = (firstLine(sections["AGENTACTIVE"]) ?? "") == "active"
        let agentDiskBinarySHA = firstLine(sections["AGENTDISKSHA"]) ?? ""
        let agentRunningHealthSHA = firstLine(sections["AGENTHEALTHSHA"]) ?? ""
        var installedManifest: AgentManifest? = nil
        if let rawManifest = sections["AGENTMANIFEST"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawManifest.isEmpty,
           let data = rawManifest.data(using: .utf8) {
            installedManifest = try? JSONDecoder().decode(AgentManifest.self, from: data)
        }

        var smsItems: [LiveSMSItem] = []
        if !agentServiceActive && modemState != "failed" && modemState != "unknown" {
            smsItems = (try? fetchSMSList(serial: serial)) ?? []
        }

        return LiveStickSnapshot(
            serial: serial,
            boardID: boardID,
            hostname: hostname,
            label: label,
            kernel: kernel,
            osName: osName,
            uptimeSeconds: uptime,
            cpuMHz: cpuKhz / 1000,
            memTotalMB: memTotal,
            memUsedMB: memUsed,
            diskSummary: diskSummary,
            activeUSBFunctions: funcs,
            detectedUSBProtocol: usbProto,
            usbIP: usbIP,
            wifiIP: wifiIP,
            wwanIP: wwanIP,
            rxBytesTotal: rxTotal,
            txBytesTotal: txTotal,
            wifiEnabled: wifiEnabled,
            wifiRole: wifiRole,
            connectedSTASSID: connectedSTASSID,
            wifiSSID: wifiSSID,
            wifiChannel: wifiChannel,
            wifiClients: clients,
            apn: apn,
            activeSIMSlot: activeSIMSlot,
            supportsSIMSwitch: supportsSIMSwitch,
            homeSubnets: homeSubnets,
            homeRoutingMode: routingMode,
            vpnStatusSummary: vpnStatusSummary,
            modemState: modemState,
            modemFailedReason: modemFailed,
            modemRevision: modemRev,
            operatorName: operatorName,
            registrationState: regState,
            accessTech: accessTech,
            signalPercent: signalPct,
            supportedBands: bands,
            voiceEmergencyOnly: voiceEmergencyOnly,
            hasSoundCard: hasSoundCard,
            smsItems: smsItems,
            activeCalls: [],
            socks5Running: socksRunning,
            installedAgentManifest: installedManifest,
            agentDisabled: firstLine(sections["DISABLED"]) == "yes",
            agentServiceActive: agentServiceActive,
            agentDiskBinarySHA: agentDiskBinarySHA,
            agentRunningVersion: firstLine(sections["AGENTVERSION"]) ?? "",
            agentRunningHealthSHA: agentRunningHealthSHA
        )
    }

    // MARK: - Embedded stickd Agent Atomic Deploy / Upgrade / Uninstall

    nonisolated func localAgentPort(for stickID: String, serial: String) -> Int {
        guard let slot = DeviceRegistry().slot(for: stickID) else { return 0 }
        return 17917 + slot
    }

    private func checkTarget(serial: String, boardID: String) throws {
        let live = try identity(serial)
        guard live.board == boardID,
              DeviceRegistry().verifiedID(serial: serial, label: live.label, boardID: boardID) != nil else {
            throw ADBError.commandFailed("设备已更换，请刷新后重试")
        }
    }

    /// Verify locally, copy an immutable snapshot into a per-attempt directory,
    /// then let the on-device installer lock, validate and replace the service.
    func deployOrUpgradeAgent(serial: String, boardID: String, payload: BundledAgentPayload,
                              localPort: Int = 17917, uninstall: Bool = false) async throws -> String {
        let adb = try requireADB()
        let operation = UUID().uuidString
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("MySticks-" + operation)
        defer { try? FileManager.default.removeItem(at: local) }
        let appVersion = Bundle.main.bundleURL.pathExtension == "app"
            ? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String : nil
        let copy = try payload.stage(in: local, appVersion: appVersion)
        try checkTarget(serial: serial, boardID: boardID)
        let remote = "/opt/mysticks/staging/" + operation
        let initCommand = "umask 077; mkdir -p /opt/mysticks/staging && chmod 700 /opt/mysticks /opt/mysticks/staging && mkdir \(remote) && echo READY"
        let initialized = try runADB(serial: serial, shellCommand: initCommand, timeout: 6)
        guard initialized.contains("READY") else { throw ADBError.commandFailed("棒端暂存目录创建失败") }
        defer {
            let cleanup = "cd \(remote) && rm -f stickd.new manifest.json.new install-update.sh stickd.candidate && rmdir \(remote)"
            _ = try? runADB(serial: serial, shellCommand: cleanup, timeout: 6)
        }
        let files = uninstall ? [copy.installerURL] : [copy.binaryURL, copy.manifestURL, copy.installerURL]
        for file in files {
            _ = try runLocal(executable: adb, arguments: ["-s", serial, "push", file.path, remote + "/" + file.lastPathComponent], timeout: 35)
        }
        try checkTarget(serial: serial, boardID: boardID)
        let installerSHA = try BundledAgentPayload.checksum(Data(contentsOf: copy.installerURL))
        let action = uninstall ? "--uninstall" : shellQuote(copy.manifest.sha256) + " " + shellQuote(operation)
        let cmd = "cd \(remote) && echo '\(installerSHA)  install-update.sh' | sha256sum -c - && sh ./install-update.sh \(action)"
        let out = try runADB(serial: serial, shellCommand: cmd, timeout: 95)
        // Legacy adbd reports zero even for shell failures. Only trust explicit sentinels.
        let sentinel = uninstall ? "[stickd] Cleanly uninstalled." : "[stickd] Atomic deploy/upgrade succeeded (sha256=\(copy.manifest.sha256))."
        guard out.contains(sentinel) else {
            if out.contains("Confirm or revert") { throw ADBError.commandFailed("请先确认或回退网络试用，再更新服务") }
            if out.contains("Downgrade blocked") { throw ADBError.commandFailed("棒端服务版本更高，已阻止降级") }
            if out.contains("Restoring prior") {
                throw ADBError.commandFailed(out.contains("Rollback verified") ? "更新未通过健康检查，已验证原版服务恢复" : "更新未完成，请复查棒端服务状态")
            }
            let detail = out.split(separator: "\n").last.map(String.init) ?? "未收到完成标志"
            throw ADBError.commandFailed("棒端安装器未完成操作。\(detail.prefix(160))")
        }
        if uninstall {
            _ = try? runLocal(executable: adb, arguments: ["-s", serial, "forward", "--remove", "tcp:\(localPort)"], timeout: 4)
        } else {
            await ensureAgentForward(serial: serial, localPort: localPort)
        }
        return out
    }

    func ensureAgentForward(serial: String, localPort: Int = 17917) async {
        guard localPort > 0, let adb = findADBPath() else { return }
        _ = try? runLocal(executable: adb, arguments: ["-s", serial, "forward", "tcp:\(localPort)", "tcp:17917"], timeout: 4)
    }

    // MARK: - SOCKS5 over ADB

    func forwardProxy(serial: String, port: Int, enabled: Bool) throws {
        let args = enabled ? ["tcp:\(port)", "tcp:10808"] : ["--remove", "tcp:\(port)"]
        _ = try runLocal(executable: try requireADB(), arguments: ["-s", serial, "forward"] + args, timeout: 5)
    }

    func runDiagnostic(serial: String?, preset: DiagnosticPreset) async throws -> String {
        if preset == .macHardwarePorts {
            let ports = (try? runLocal(executable: "/usr/sbin/networksetup", arguments: ["-listallhardwareports"], timeout: 5)) ?? ""
            let routes = (try? runLocal(executable: "/usr/sbin/netstat", arguments: ["-rn", "-f", "inet"], timeout: 5)) ?? ""
            return "=== macOS Hardware Ports ===\n\(ports)\n=== macOS IPv4 Routes ===\n\(routes)"
        }
        guard let serial else {
            throw ADBError.commandFailed("当前未连接真机 ADB 设备")
        }
        let cmd: String
        switch preset {
        case .gadgetStatus:
            cmd = "ls -la /sys/kernel/config/usb_gadget/g1/configs/c1.1/; echo '--- UDC ---'; cat /sys/kernel/config/usb_gadget/g1/UDC"
        case .modemSummary:
            cmd = "LC_ALL=C mmcli -m any -K | grep -E '^modem\\.(generic\\.(state|state-failed-reason|revision|plugin|primary-port|signal-quality|supported-bands)|3gpp\\.|voice\\.)' | head -n 50"
        case .qmiServices:
            cmd = "qmicli -p -d /dev/wwan0qmi0 --get-service-version-info"
        case .qmiRoutes:
            cmd = "qmicli -p -d /dev/wwan0qmi0 --wms-get-routes"
        case .qmiVoice:
            cmd = "qmicli -p -d /dev/wwan0qmi0 --voice-get-config"
        case .networkRoutes:
            cmd = "ip -br addr; echo '--- Routes ---'; ip route; echo '--- Option 121 ---'; cat \(option121ConfPath) 2>/dev/null || echo '(未配置回家分流)'"
        case .macHardwarePorts:
            cmd = ""
        }
        return try runADB(serial: serial, shellCommand: cmd, timeout: 8)
    }

    // MARK: - Private helpers

    private func fetchSMSList(serial: String) throws -> [LiveSMSItem] {
        let listRaw = try runADB(serial: serial, shellCommand: "LC_ALL=C mmcli -m any --messaging-list-sms", timeout: 6)
        var ids: [String] = []
        for line in listRaw.split(whereSeparator: \.isNewline) {
            if let range = line.range(of: #"/SMS/(\d+)"#, options: .regularExpression) {
                let id = String(line[range]).replacingOccurrences(of: "/SMS/", with: "")
                ids.append(id)
            }
        }
        var items: [LiveSMSItem] = []
        for id in ids.prefix(20) {
            guard let detail = try? runADB(serial: serial, shellCommand: "LC_ALL=C mmcli --sms=\(id) -K", timeout: 4) else { continue }
            var num = "未知"
            var text = ""
            var ts = ""
            var st = "received"
            for line in detail.split(whereSeparator: \.isNewline) {
                guard let sep = line.firstIndex(of: ":") else { continue }
                let k = line[..<sep].trimmingCharacters(in: .whitespaces)
                let v = line[line.index(after: sep)...].trimmingCharacters(in: .whitespaces)
                if k == "sms.content.number" { num = v }
                else if k == "sms.content.text" { text = v }
                else if k == "sms.properties.timestamp" { ts = v }
                else if k == "sms.properties.state" { st = v }
            }
            if !text.isEmpty {
                items.append(LiveSMSItem(id: id, number: num, text: text, timestamp: ts, state: st))
            }
        }
        return items
    }

    private func requireADB() throws -> String {
        guard let path = findADBPath() else { throw ADBError.adbNotFound }
        return path
    }

    private func runADB(serial: String, shellCommand: String, timeout: TimeInterval) throws -> String {
        let adb = try requireADB()
        return try runLocal(executable: adb, arguments: ["-s", serial, "shell", shellCommand], timeout: timeout)
    }

    private func runLocal(executable: String, arguments: [String], timeout: TimeInterval) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            process.terminate()
            throw ADBError.commandFailed("命令执行超时（>\(Int(timeout))s）")
        }

        let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let rawStdout = String(data: outData, encoding: .utf8)?.replacingOccurrences(of: "\r", with: "") ?? ""
        let stdout = stripANSI(rawStdout)
        let stderr = stripANSI(String(data: errData, encoding: .utf8)?.replacingOccurrences(of: "\r", with: "") ?? "")

        if process.terminationStatus != 0 {
            throw ADBError.commandFailed(stderr.isEmpty ? stdout : stderr)
        }
        return stdout
    }

    private func parseSections(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        var currentKey: String?
        var buffer: [String] = []

        for line in raw.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("@@") && trimmed.hasSuffix("@@") && trimmed.count > 4 {
                if let key = currentKey {
                    result[key] = buffer.joined(separator: "\n")
                }
                let nextKey = String(trimmed.dropFirst(2).dropLast(2))
                currentKey = (nextKey == "END") ? nil : nextKey
                buffer = []
            } else if currentKey != nil {
                buffer.append(line)
            }
        }
        if let key = currentKey {
            result[key] = buffer.joined(separator: "\n")
        }
        return result
    }

    private func lines(_ text: String?) -> [String] {
        guard let text else { return [] }
        return text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func firstLine(_ text: String?) -> String? {
        lines(text).first
    }

    private func extractLabel(from hostname: String, fallback: String) -> String {
        if hostname.contains("1917") { return "1917" }
        if hostname.contains("1679") || hostname == "4G-wifi" { return "1679" }
        return hostname.isEmpty ? fallback : hostname
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"\u{001B}\[[0-9;?]*[ -/]*[@-~]"#,
            with: "",
            options: .regularExpression
        )
    }

    /// Splits an `nmcli -t` line respecting backslash-escaped colons (`\:`) and backslashes (`\\`).
    private func splitNMCLITerseLine(_ line: String, expectedFields: Int) -> [String] {
        var fields: [String] = []
        var current = ""
        var escaping = false
        for ch in line {
            if escaping {
                current.append(ch)
                escaping = false
            } else if ch == "\\" {
                escaping = true
            } else if ch == ":" && fields.count < expectedFields - 1 {
                fields.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaping { current.append("\\") }
        fields.append(current)
        return fields
    }
}
