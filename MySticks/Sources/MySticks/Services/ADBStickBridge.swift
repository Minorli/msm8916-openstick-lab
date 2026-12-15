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
    let agentServiceActive: Bool
    let agentDiskBinarySHA: String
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
    private let socksPort = 10808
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

    func listDevices() async throws -> [ADBDeviceSummary] {
        let out = try runLocal(executable: try requireADB(), arguments: ["devices", "-l"], timeout: 5)
        var result: [ADBDeviceSummary] = []
        for rawLine in out.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("List of devices") || line.hasPrefix("*") {
                continue
            }
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count >= 2 else { continue }
            let serial = parts[0]
            let state = parts[1]
            let model = parts.first(where: { $0.hasPrefix("model:") })?.replacingOccurrences(of: "model:", with: "") ?? "OpenStick"
            if state == "device" {
                result.append(ADBDeviceSummary(serial: serial, state: state, model: model))
            }
        }
        return result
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
        let script = #"""
export LC_ALL=C.UTF-8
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
echo "@@AGENTDISKSHA@@"
sha256sum /opt/mysticks/bin/stickd 2>/dev/null | awk '{print $1}' || true
echo "@@AGENTHEALTHSHA@@"
python3 -c "import urllib.request,json; print(json.loads(urllib.request.urlopen('http://127.0.0.1:17917/healthz',timeout=1).read()).get('sha256',''))" 2>/dev/null || true
echo "@@END@@"
"""#
        let raw = try runADB(serial: serial, shellCommand: script, timeout: 8)
        let sections = parseSections(raw)

        let hostname = firstLine(sections["HOST"]) ?? "openstick"
        let boardID = firstLine(sections["BOARDID"]) ?? serial
        let label = extractLabel(from: hostname, fallback: serial)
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
                    clients.append(ConnectedClient(name: host, ipAddress: ip, signalRSSI: -55))
                }
            }
        }
        for line in lines(sections["NEIGH"]) {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count >= 4, parts[0].contains("."), !line.contains("FAILED"), !seenIPs.contains(parts[0]) {
                seenIPs.insert(parts[0])
                let mac = parts.firstIndex(of: "lladdr").flatMap { $0 + 1 < parts.count ? parts[$0 + 1] : nil } ?? parts[0]
                clients.append(ConnectedClient(name: mac, ipAddress: parts[0], signalRSSI: -60))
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
        if modemState != "failed" && modemState != "unknown" {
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
            agentServiceActive: agentServiceActive,
            agentDiskBinarySHA: agentDiskBinarySHA,
            agentRunningHealthSHA: agentRunningHealthSHA
        )
    }

    // MARK: - Wi-Fi AP & STA Controls

    func setHotspotEnabled(serial: String, enabled: Bool) async throws {
        let cmd = enabled
            ? "nmcli dev disconnect wlan0 2>/dev/null || true; nmcli con up WIFI"
            : "nmcli con down WIFI 2>/dev/null || nmcli dev disconnect wlan0 2>/dev/null || true"
        _ = try runADB(serial: serial, shellCommand: cmd, timeout: 12)
    }

    func updateHotspotConfig(serial: String, ssid: String, password: String?, channel: Int) async throws {
        let safeSSID = shellQuote(ssid)
        var cmd = "nmcli con modify WIFI 802-11-wireless.ssid \(safeSSID) 802-11-wireless.channel \(channel)"
        if let password, password.count >= 8 {
            cmd += " wifi-sec.psk \(shellQuote(password))"
        }
        cmd += " && nmcli con up WIFI"
        _ = try runADB(serial: serial, shellCommand: cmd, timeout: 12)
    }

    /// Scans nearby 2.4GHz Wi-Fi networks using NetworkManager (temporarily pauses AP if needed).
    /// Uses LC_ALL=C.UTF-8 and `-c no` to avoid ANSI color codes or mangled Chinese SSIDs in adbd PTY.
    func scanWiFiNetworks(serial: String) async throws -> [ScannedWiFiNetwork] {
        let script = """
        export LC_ALL=C.UTF-8 LANG=C.UTF-8
        was_ap=0
        if nmcli -c no -t -f DEVICE,STATE,CONNECTION dev status | grep -q '^wlan0:connected:WIFI$'; then
            was_ap=1
            nmcli -c no con down WIFI >/dev/null 2>&1 || true
            sleep 0.8
        fi
        echo "@@WIFILIST@@"
        nmcli -c no -t -f IN-USE,SIGNAL,CHAN,SECURITY,SSID dev wifi list --rescan yes 2>/dev/null || true
        echo "@@WIFIEND@@"
        if [ "$was_ap" -eq 1 ]; then
            nmcli -c no con up WIFI >/dev/null 2>&1 || true
        fi
        """
        let raw = try runADB(serial: serial, shellCommand: script, timeout: 18)
        let sections = parseSections(raw)
        let body = sections["WIFILIST"] ?? raw

        var networks: [ScannedWiFiNetwork] = []
        var seenSSIDs = Set<String>()
        for line in lines(body) {
            let parts = splitNMCLITerseLine(line, expectedFields: 5)
            guard parts.count == 5 else { continue }
            let inUse = parts[0].trimmingCharacters(in: .whitespaces) == "*"
            guard let signal = Int(parts[1].trimmingCharacters(in: .whitespaces)),
                  let channel = Int(parts[2].trimmingCharacters(in: .whitespaces)) else {
                continue
            }
            let security = parts[3].trimmingCharacters(in: .whitespaces).isEmpty ? "开放" : parts[3].trimmingCharacters(in: .whitespaces)
            let ssid = parts[4].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ssid.isEmpty, ssid != "--", seenSSIDs.insert(ssid).inserted else { continue }
            networks.append(ScannedWiFiNetwork(ssid: ssid, signal: signal, security: security, channel: channel, inUse: inUse))
        }
        return networks.sorted { $0.signal > $1.signal }
    }

    /// Switches hardware SIM MUX via /sys/class/leds/sim:* GPIOs (verified on 1917):
    /// - slot 1: External physical SIM tray (en=0 sel=1 en2=0 sel2=0)
    /// - slot 2: Onboard soldered MFF2 IoT chip (en=0 sel=0 en2=0 sel2=1)
    func switchSIMSlot(serial: String, slot: Int) async throws {
        let sel = (slot == 2) ? 0 : 1
        let sel2 = (slot == 2) ? 1 : 0
        let script = """
        set -e
        [ -w /sys/class/leds/sim:sel/brightness ] || { echo "当前板型未暴露 sim:sel GPIO" >&2; exit 1; }
        qmicli -p -d /dev/wwan0qmi0 --uim-sim-power-off=1 >/dev/null 2>&1 || true
        echo 0 > /sys/class/leds/sim:en/brightness
        echo \(sel) > /sys/class/leds/sim:sel/brightness
        echo 0 > /sys/class/leds/sim:en2/brightness
        echo \(sel2) > /sys/class/leds/sim:sel2/brightness
        sleep 0.3
        qmicli -p -d /dev/wwan0qmi0 --uim-sim-power-on=1 >/dev/null 2>&1 || true
        sleep 1.2
        systemctl restart ModemManager >/dev/null 2>&1 || true
        """
        _ = try runADB(serial: serial, shellCommand: script, timeout: 14)
    }

    func connectWiFiSTA(serial: String, ssid: String, password: String) async throws {
        let cmd: String
        if password.isEmpty {
            cmd = "nmcli con down WIFI 2>/dev/null || true; nmcli dev wifi connect \(shellQuote(ssid)) ifname wlan0"
        } else {
            cmd = "nmcli con down WIFI 2>/dev/null || true; nmcli dev wifi connect \(shellQuote(ssid)) password \(shellQuote(password)) ifname wlan0"
        }
        _ = try runADB(serial: serial, shellCommand: cmd, timeout: 18)
    }

    // MARK: - Home Split-Routing (RFC 3442 DHCP Option 121)

    /// Configures dnsmasq on usb0 to push Classless Static Routes (Option 121) to macOS without modifying any macOS settings:
    /// - splitHomeOnly: suppresses default gateway (Option 3/6) & pushes ONLY home subnets -> NEVER steals Mac Wi-Fi even on a brand-new Mac!
    /// - full4GAndHome: pushes home subnets + 0.0.0.0/0 -> routes both internet & home traffic over 4G stick.
    func applyHomeRoutesOption121(serial: String, subnets: [String], mode: HomeRoutingMode, gatewayIP: String = "192.168.68.1") async throws {
        let gw = (gatewayIP.isEmpty || gatewayIP == "—") ? "192.168.68.1" : gatewayIP
        let cleaned = subnets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains("/") && $0 != "0.0.0.0/0" }

        let script: String
        if cleaned.isEmpty && mode == .full4GAndHome {
            script = """
            rm -f \(option121ConfPath)
            nmcli con down usb >/dev/null 2>&1 || true
            ip link set usb0 down 2>/dev/null || true
            sleep 0.8
            ip link set usb0 up 2>/dev/null || true
            nmcli con up usb >/dev/null 2>&1 || true
            echo cleared
            """
        } else {
            let pairs = cleaned.map { "\($0),\(gw)" }.joined(separator: ",")
            let confBody: String
            switch mode {
            case .splitHomeOnly:
                var lines = [
                    "# Managed by MySticks (Stick-Side Split-Routing: Home Only, No Default Gateway)",
                    "dhcp-option=usb0,3",
                    "dhcp-option=usb0,6"
                ]
                if !pairs.isEmpty {
                    lines.append("dhcp-option=usb0,121,\(pairs)")
                }
                confBody = lines.joined(separator: "\n")
            case .full4GAndHome:
                let opt121 = pairs.isEmpty
                    ? "dhcp-option=usb0,121,0.0.0.0/0,\(gw)"
                    : "dhcp-option=usb0,121,\(pairs),0.0.0.0/0,\(gw)"
                confBody = "# Managed by MySticks (Stick-Side Full 4G + Home)\n\(opt121)"
            }
            script = """
            mkdir -p /etc/NetworkManager/dnsmasq-shared.d
            printf '%s\\n' \(shellQuote(confBody)) > \(option121ConfPath)
            nmcli con down usb >/dev/null 2>&1 || true
            ip link set usb0 down 2>/dev/null || true
            sleep 0.8
            ip link set usb0 up 2>/dev/null || true
            nmcli con up usb >/dev/null 2>&1 || true
            cat \(option121ConfPath)
            """
        }
        _ = try runADB(serial: serial, shellCommand: script, timeout: 12)
    }

    // MARK: - Modem & USB Gadget Controls

    func setAPN(serial: String, apn: String) async throws {
        let cmd = "nmcli con modify modem gsm.apn \(shellQuote(apn))"
        _ = try runADB(serial: serial, shellCommand: cmd, timeout: 8)
    }

    func setAirplaneMode(serial: String, enabled: Bool) async throws {
        let cmd = enabled
            ? "nmcli radio wwan off; mmcli -m any --disable 2>/dev/null || true"
            : "nmcli radio wwan on; mmcli -m any --enable 2>/dev/null || true"
        _ = try runADB(serial: serial, shellCommand: cmd, timeout: 10)
    }

    /// Safely switches USB gadget protocol using pure Linux configfs + systemd-run + adbd restart + auto-fallback.
    /// Does NOT touch /usr/sbin/linux-usb-gadget so replugging always restores stock firmware config.
    func switchUSBProtocol(serial: String, mode: USBProtocolMode) async throws {
        let funcDir: String
        let devClass: String
        let devSubClass: String
        let devProtocol: String
        let pid: String

        switch mode {
        case .cdcNCM:
            funcDir = "ncm.usb0"
            devClass = "0xef"; devSubClass = "0x02"; devProtocol = "0x01"; pid = "0xd002"
        case .cdcECM:
            funcDir = "ecm.usb0"
            devClass = "0xef"; devSubClass = "0x02"; devProtocol = "0x01"; pid = "0xd003"
        case .rndis:
            funcDir = "rndis.rndis.1"
            devClass = "0x00"; devSubClass = "0x00"; devProtocol = "0x00"; pid = "0xd001"
        case .adbOnly:
            funcDir = ""
            devClass = "0x00"; devSubClass = "0x00"; devProtocol = "0x00"; pid = "0xd001"
        }

        let createNetBlock: String
        if funcDir.isEmpty {
            createNetBlock = "# ADB only"
        } else {
            createNetBlock = """
            mkdir -p "$G/functions/\(funcDir)"
            echo "02:19:17:00:00:01" > "$G/functions/\(funcDir)/dev_addr" 2>/dev/null || true
            echo "02:19:17:00:00:02" > "$G/functions/\(funcDir)/host_addr" 2>/dev/null || true
            ln -s "$G/functions/\(funcDir)" "$G/configs/c1.1/\(funcDir)"
            """
        }

        let ensureSafeDHCP = (mode == .cdcNCM || mode == .cdcECM) ? """
        if [ ! -f \(option121ConfPath) ]; then
            mkdir -p /etc/NetworkManager/dnsmasq-shared.d
            printf '# Safe default by MySticks: do not steal Mac Wi-Fi default route\\ndhcp-option=usb0,3\\ndhcp-option=usb0,6\\n' > \(option121ConfPath)
        fi
        """ : ""

        let script = """
        \(ensureSafeDHCP)
        cat > /tmp/mysticks_usb_switch.sh <<'EOF'
        #!/bin/sh
        set -u
        exec >/tmp/mysticks_usb_switch.log 2>&1
        G=/sys/kernel/config/usb_gadget/g1
        UDC=$(ls /sys/class/udc | head -n 1)
        sleep 0.5
        echo "" > "$G/UDC" || true
        pkill -x adbd || true
        sleep 0.5
        for l in "$G/configs/c1.1"/*; do
            [ -L "$l" ] || continue
            target=$(basename "$(readlink "$l")")
            case "$target" in
                ffs.*) ;;
                *) rm -f "$l" ;;
            esac
        done
        for d in "$G/functions"/rndis.* "$G/functions"/ecm.* "$G/functions"/ncm.*; do
            [ -d "$d" ] && rmdir "$d" || true
        done
        echo \(devClass) > "$G/bDeviceClass" || true
        echo \(devSubClass) > "$G/bDeviceSubClass" || true
        echo \(devProtocol) > "$G/bDeviceProtocol" || true
        echo \(pid) > "$G/idProduct" || true
        \(createNetBlock)
        umount /dev/usb-ffs/adb || true
        mkdir -p /dev/usb-ffs/adb
        mount -t functionfs adb /dev/usb-ffs/adb
        adbd -D &
        i=0
        while [ ! -e /dev/usb-ffs/adb/ep1 ] && [ "$i" -lt 30 ]; do
            sleep 0.2
            i=$((i + 1))
        done
        if ! echo "$UDC" > "$G/UDC"; then
            pkill -x adbd || true
            umount /dev/usb-ffs/adb || true
            /usr/sbin/linux-usb-gadget setup || true
        fi
        sleep 1.5
        nmcli con up usb || true
        EOF
        chmod +x /tmp/mysticks_usb_switch.sh
        systemd-run -p KillMode=none --unit=mysticks-usb-switch --collect /tmp/mysticks_usb_switch.sh
        """
        _ = try runADB(serial: serial, shellCommand: script, timeout: 6)
    }

    func sendSMS(serial: String, number: String, body: String) async throws {
        let escapedBody = body.replacingOccurrences(of: "'", with: "")
        let escapedNum = number.replacingOccurrences(of: "'", with: "")
        let cmd = """
        set -e
        out=$(mmcli -m any --messaging-create-sms="text='\(escapedBody)',number='\(escapedNum)'")
        sms_id=$(printf '%s' "$out" | sed -n 's|.*/SMS/\\([0-9][0-9]*\\).*|\\1|p' | head -n 1)
        [ -n "$sms_id" ] || { echo "无法创建短信对象: $out" >&2; exit 1; }
        mmcli -s "$sms_id" --send
        """
        _ = try runADB(serial: serial, shellCommand: cmd, timeout: 12)
    }

    func startCall(serial: String, number: String) async throws -> String {
        let safeNum = number.filter { "0123456789+*#".contains($0) }
        guard !safeNum.isEmpty else { throw ADBError.commandFailed("无效号码") }
        let cmd = """
        set -e
        out=$(mmcli -m any --voice-create-call="number=\(safeNum)")
        call_id=$(printf '%s' "$out" | sed -n 's|.*/Call/\\([0-9][0-9]*\\).*|\\1|p' | head -n 1)
        [ -n "$call_id" ] || { echo "$out" >&2; exit 1; }
        mmcli -o "$call_id" --start
        echo "$call_id"
        """
        return try runADB(serial: serial, shellCommand: cmd, timeout: 10)
    }

    func hangupAllCalls(serial: String) async throws {
        _ = try runADB(serial: serial, shellCommand: "mmcli -m any --voice-hangup-all", timeout: 8)
    }

    // MARK: - Embedded stickd Agent Atomic Deploy / Upgrade / Uninstall

    nonisolated func localAgentPort(for stickID: String, serial: String) -> Int {
        if stickID == "1917" { return 17917 }
        if stickID == "1679" { return 17918 }
        let key = stickID.isEmpty ? serial : stickID
        let hash = key.utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
        return 17919 + abs(hash % 80)
    }

    func deployOrUpgradeAgent(serial: String, payload: BundledAgentPayload, localPort: Int = 17917) async throws -> String {
        let adb = try requireADB()
        _ = try runADB(serial: serial, shellCommand: "mkdir -p /opt/mysticks/staging", timeout: 6)
        _ = try runLocal(executable: adb, arguments: ["-s", serial, "push", payload.binaryURL.path, "/opt/mysticks/staging/stickd.new"], timeout: 30)
        _ = try runLocal(executable: adb, arguments: ["-s", serial, "push", payload.manifestURL.path, "/opt/mysticks/staging/manifest.json.new"], timeout: 10)
        _ = try runLocal(executable: adb, arguments: ["-s", serial, "push", payload.installerURL.path, "/opt/mysticks/staging/install-update.sh"], timeout: 10)

        let out = try runADB(
            serial: serial,
            shellCommand: "chmod +x /opt/mysticks/staging/install-update.sh && sh /opt/mysticks/staging/install-update.sh \(shellQuote(payload.manifest.sha256))",
            timeout: 25
        )
        // Legacy adbd on OpenStick always returns exit code 0; verify explicit success sentinel.
        guard out.contains("[stickd] Atomic deploy/upgrade succeeded") else {
            throw ADBError.commandFailed(out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        _ = try? runLocal(executable: adb, arguments: ["-s", serial, "forward", "tcp:\(localPort)", "tcp:17917"], timeout: 5)
        return out
    }

    func uninstallAgent(serial: String, installerURL: URL, localPort: Int = 17917) async throws -> String {
        let adb = try requireADB()
        _ = try? runLocal(executable: adb, arguments: ["-s", serial, "forward", "--remove", "tcp:\(localPort)"], timeout: 4)
        _ = try runADB(serial: serial, shellCommand: "mkdir -p /tmp/mysticks-uninst", timeout: 5)
        _ = try runLocal(executable: adb, arguments: ["-s", serial, "push", installerURL.path, "/tmp/mysticks-uninst/install-update.sh"], timeout: 10)
        let out = try runADB(serial: serial, shellCommand: "sh /tmp/mysticks-uninst/install-update.sh --uninstall && rm -rf /tmp/mysticks-uninst", timeout: 15)
        guard out.contains("[stickd] Cleanly uninstalled.") else {
            throw ADBError.commandFailed(out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }

    func ensureAgentForward(serial: String, localPort: Int = 17917) async {
        guard let adb = findADBPath() else { return }
        _ = try? runLocal(executable: adb, arguments: ["-s", serial, "forward", "tcp:\(localPort)", "tcp:17917"], timeout: 4)
    }

    // MARK: - SOCKS5 over ADB

    func startSOCKS5Proxy(serial: String) async throws -> Int {
        let pyScript = #"""
import asyncio, os, socket, struct

HOST = "127.0.0.1"
PORT = 10808

async def pipe(reader, writer):
    try:
        while True:
            data = await reader.read(16384)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except Exception:
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass

async def handle(reader, writer):
    try:
        hdr = await reader.readexactly(2)
        if hdr[0] != 5:
            writer.close(); return
        nmethods = hdr[1]
        await reader.readexactly(nmethods)
        writer.write(b"\x05\x00")
        await writer.drain()

        req = await reader.readexactly(4)
        ver, cmd, _, atyp = req
        if ver != 5 or cmd != 1:
            writer.write(b"\x05\x07\x00\x01\x00\x00\x00\x00\x00\x00")
            await writer.drain(); writer.close(); return

        if atyp == 1:
            addr = socket.inet_ntoa(await reader.readexactly(4))
        elif atyp == 3:
            ln = (await reader.readexactly(1))[0]
            addr = (await reader.readexactly(ln)).decode("utf-8", errors="ignore")
        elif atyp == 4:
            addr = socket.inet_ntop(socket.AF_INET6, await reader.readexactly(16))
        else:
            writer.close(); return
        port = struct.unpack("!H", await reader.readexactly(2))[0]

        try:
            r_reader, r_writer = await asyncio.wait_for(asyncio.open_connection(addr, port), timeout=10)
        except Exception:
            writer.write(b"\x05\x04\x00\x01\x00\x00\x00\x00\x00\x00")
            await writer.drain(); writer.close(); return

        writer.write(b"\x05\x00\x00\x01\x00\x00\x00\x00\x00\x00")
        await writer.drain()
        await asyncio.gather(pipe(reader, r_writer), pipe(r_reader, writer))
    except Exception:
        try:
            writer.close()
        except Exception:
            pass

async def main():
    with open("/tmp/mysticks_socks5.pid", "w") as f:
        f.write(str(os.getpid()))
    server = await asyncio.start_server(handle, HOST, PORT)
    async with server:
        await server.serve_forever()

asyncio.run(main())
"""#
        let deployCmd = """
        if [ -f /tmp/mysticks_socks5.pid ]; then
            kill "$(cat /tmp/mysticks_socks5.pid)" 2>/dev/null || true
            rm -f /tmp/mysticks_socks5.pid
        fi
        cat > /tmp/mysticks_socks5.py <<'PYEOF'
        \(pyScript)
        PYEOF
        systemd-run --unit=mysticks-socks5 --collect /usr/bin/python3 /tmp/mysticks_socks5.py
        sleep 0.6
        if [ -f /tmp/mysticks_socks5.pid ] && kill -0 "$(cat /tmp/mysticks_socks5.pid)" 2>/dev/null; then
            echo OK
        else
            echo "SOCKS5 启动失败" >&2
            exit 1
        fi
        """
        _ = try runADB(serial: serial, shellCommand: deployCmd, timeout: 8)
        let adb = try requireADB()
        _ = try runLocal(executable: adb, arguments: ["-s", serial, "forward", "tcp:\(socksPort)", "tcp:\(socksPort)"], timeout: 5)
        return socksPort
    }

    func stopSOCKS5Proxy(serial: String) async throws {
        let stopCmd = """
        systemctl stop mysticks-socks5 2>/dev/null || true
        if [ -f /tmp/mysticks_socks5.pid ]; then
            kill "$(cat /tmp/mysticks_socks5.pid)" 2>/dev/null || true
            rm -f /tmp/mysticks_socks5.pid
        fi
        """
        _ = try runADB(serial: serial, shellCommand: stopCmd, timeout: 6)
        let adb = try requireADB()
        _ = try? runLocal(executable: adb, arguments: ["-s", serial, "forward", "--remove", "tcp:\(socksPort)"], timeout: 4)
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
