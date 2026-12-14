import SwiftUI

struct ModesNetworkView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    @State private var apnDraft: String = ""
    @State private var ssidDraft: String = ""
    @State private var passwordDraft: String = ""
    @State private var showPassword: Bool = false

    @State private var wifiTab: Int = 0 // 0 = AP 热点, 1 = STA 搜网客户端
    @State private var connectingSSID: String?
    @State private var staPasswordDraft: String = ""

    @State private var subnetInput: String = ""
    @State private var draftSubnets: [String] = []
    @State private var draftRoutingMode: HomeRoutingMode = .splitHomeOnly
    @State private var draftHomeDNS: String = ""
    @State private var draftHomeSuffixes: String = ""
    @State private var draftWGConfig: String = ""
    @State private var showWGEditor: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                homeSplitRoutingSection
                wireGuardSection
                workModeSection
                usbProtocolSection
                wifiRadioSection
                cellularSection
            }
            .padding(22)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { syncDrafts() }
        .onChange(of: stick.id) { _, _ in syncDrafts() }
        .onChange(of: store.macWiFiOnline) { _, wifiOnline in
            if !wifiOnline && !store.demoModeEnabled {
                draftRoutingMode = .full4GAndHome
            }
        }
        .onChange(of: stick.homeSubnets) { _, newVal in
            if draftSubnets.isEmpty && !newVal.isEmpty {
                draftSubnets = newVal
            }
        }
        .onChange(of: stick.wgConfigPreview) { _, newVal in
            if !showWGEditor && !newVal.isEmpty {
                draftWGConfig = newVal
            }
        }
    }

    private var workModeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("工作模式")
                .font(.headline)
            Text("根据出差、桌面直连或共享场景切换棒子的网络工作方式。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                ForEach(StickWorkMode.allCases) { mode in
                    let selected = stick.workMode == mode
                    Button {
                        store.setWorkMode(mode, for: stick.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Image(systemName: mode.symbol)
                                    .font(.title3)
                                    .foregroundStyle(selected ? .blue : .secondary)
                                Spacer()
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? .blue : .secondary.opacity(0.4))
                            }

                            Text(mode.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)

                            Text(mode.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.11) : Color(nsColor: .controlBackgroundColor))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08), lineWidth: selected ? 1.4 : 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var homeSplitRoutingSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("① Mac 怎么用这只棒子（USB 分流）")
                            .font(.headline)
                        Text("DHCP Option 121")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.blue.opacity(0.14)))
                            .foregroundStyle(.blue)
                        if stick.mssClampingActive {
                            Text("MSS 防黑洞已启")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(.green.opacity(0.14)))
                                .foregroundStyle(.green)
                        }
                    }
                    Text("决定 Mac 哪些流量交给棒子；全配置保存在棒内，换任何 Mac 零设置即插即用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("写入棒子 DHCP 生效") {
                    let suffixes = draftHomeSuffixes
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    store.applyHomeSubnets(
                        draftSubnets,
                        mode: draftRoutingMode,
                        dnsServer: draftHomeDNS,
                        suffixes: suffixes,
                        for: stick.id
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            // P1.5: Automatic failover watching Mac Wi-Fi (0 macOS settings touched!)
            HStack {
                Toggle("随 Mac Wi-Fi 断网自动切全量 4G（连回 Wi-Fi 自动恢复仅回家分流）", isOn: $store.autoSwitch4GOnWiFiLoss)
                    .toggleStyle(.switch)
                    .font(.subheadline)
                Spacer()
                Label(store.macWiFiOnline ? "Mac Wi-Fi 在线" : "Mac Wi-Fi 断开", systemImage: store.macWiFiOnline ? "wifi" : "wifi.slash")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(store.macWiFiOnline ? .green : .orange)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.035)))

            // Stick-side DHCP mode selector (disable split-only when Mac has no Wi-Fi!)
            let splitDisabled = (!store.macWiFiOnline && !store.demoModeEnabled)
            HStack(spacing: 10) {
                ForEach(HomeRoutingMode.allCases) { mode in
                    routingModeButton(mode, splitDisabled: splitDisabled)
                }
            }

            if splitDisabled {
                Label("当前 Mac 未连接 Wi-Fi，已锁定「全量走 4G」以防断网；连回 Wi-Fi 后即可恢复选择「仅回家走 4G」。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else {
                Text(draftRoutingMode.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // Subnet input & presets
            HStack(spacing: 8) {
                TextField("添加回家网段 CIDR，例如 172.16.0.0/24", text: $subnetInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 290)
                    .onSubmit { addSubnet() }

                Button("添加") { addSubnet() }
                    .controlSize(.small)

                Divider().frame(height: 16)

                Button("+ 172.16/24") { addPreset("172.16.0.0/24") }
                    .controlSize(.small)
                Button("+ WG 10.8/24") { addPreset("10.8.0.0/24") }
                    .controlSize(.small)
                Button("+ Tailscale") { addPreset("100.64.0.0/10") }
                    .controlSize(.small)
            }

            // Active subnet chips
            if draftSubnets.isEmpty {
                Text("尚未添加回家网段（当前仅下发默认路由；添加网段后可实现 Wi-Fi / 4G 智能分流）。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 8) {
                    ForEach(draftSubnets, id: \.self) { cidr in
                        HStack(spacing: 5) {
                            Image(systemName: "house.fill")
                                .font(.caption2)
                                .foregroundStyle(.blue)
                            Text(cidr)
                                .font(.system(.caption, design: .monospaced).weight(.medium))
                            Button {
                                draftSubnets.removeAll { $0 == cidr }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.blue.opacity(0.11)))
                    }
                    Spacer()
                }
            }

            Divider()

            // P1.6: Split-DNS for internal home domains
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("回家内网 DNS")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 96, alignment: .trailing)
                    TextField("例如 192.168.10.1（可选）", text: $draftHomeDNS)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                    Text("内网域名后缀")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("例如 lan, home.arpa", text: $draftHomeSuffixes)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                }
            }

            Divider()

            // macOS Service Order & Stick VPN summary
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("macOS 网络服务优先级")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if store.macServiceOrder.isEmpty {
                        Text("正在读取 macOS 服务顺序…")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else {
                        ForEach(store.macServiceOrder.prefix(4)) { item in
                            HStack(spacing: 6) {
                                Text("#\(item.order)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(item.serviceName)
                                    .font(.caption)
                                if !item.device.isEmpty {
                                    Text("(\(item.device))")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                }
                                if item.isWiFi {
                                    Text("主出口")
                                        .font(.caption2)
                                        .foregroundStyle(.green)
                                } else if item.isUSBStick {
                                    Text("4G 棒")
                                        .font(.caption2)
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 4) {
                    Text("棒内回家隧道（WireGuard / Tailscale）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Label(stick.vpnStatusSummary, systemImage: "lock.shield.fill")
                        .font(.caption)
                        .foregroundStyle(.primary)
                    Text("提示：确保「Wi-Fi」排在「4G USB 网卡」之前，即可自动达成有 Wi-Fi 分流、无 Wi-Fi 全切 4G。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var wireGuardSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("② 棒子出口与科学上网（WireGuard）")
                            .font(.headline)
                        Text(stick.wgEgressMode.rawValue)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(stick.wgEgressMode == .globalHome ? Color.purple.opacity(0.16) : (stick.wgActive ? Color.green.opacity(0.16) : Color.secondary.opacity(0.14))))
                            .foregroundStyle(stick.wgEgressMode == .globalHome ? .purple : (stick.wgActive ? .green : .secondary))
                    }
                    Text(stick.wgInstalled
                         ? "决定棒子收到流量后往哪走：可直出 4G、仅回家内网，或一键全局走家里 OpenWrt 科学上网。"
                         : "内核已原生编入 WireGuard 模块；联网后执行 apt install -y wireguard-tools 即可启用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(showWGEditor ? "收起配置" : "编辑配置") {
                    if !showWGEditor && !stick.wgConfigPreview.isEmpty {
                        draftWGConfig = stick.wgConfigPreview
                    }
                    showWGEditor.toggle()
                }
                .controlSize(.small)
            }

            // Clean 3-way WireGuard egress mode selector
            HStack(spacing: 10) {
                ForEach(WireGuardEgressMode.allCases) { mode in
                    wireGuardModeButton(mode)
                }
            }

            Text(stick.wgEgressMode.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)

            if showWGEditor {
                TextEditor(text: $draftWGConfig)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 140)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12), lineWidth: 0.75))

                HStack {
                    Text("粘贴标准 [Interface] / [Peer] 配置，将以 0600 权限保存至棒内 /opt/mysticks/wg/home.conf（保留 <KEEP_EXISTING_PRIVATE_KEY> 可仅改网段/Endpoint 不覆盖原私钥）。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("保存 WireGuard 配置") {
                        store.saveWireGuard(config: draftWGConfig, enabled: nil, for: stick.id)
                        showWGEditor = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var usbProtocolSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("USB Gadget 网卡协议（安全临时切换）")
                        .font(.headline)
                    Text("切换后保留 ADB 并自带失败自动回退；不改写开机脚本，拔插即可还原。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("重置为 RNDIS") {
                    store.setUSBProtocol(.rndis, for: stick.id)
                }
                .controlSize(.small)
            }

            VStack(spacing: 8) {
                ForEach(USBProtocolMode.allCases) { proto in
                    let selected = stick.usbProtocol == proto
                    Button {
                        store.setUSBProtocol(proto, for: stick.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected ? .blue : .secondary)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(proto.rawValue)
                                        .font(.subheadline.weight(.semibold))
                                    Text(proto.badge)
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(proto == .cdcNCM ? Color.green.opacity(0.16) : Color.secondary.opacity(0.12)))
                                        .foregroundStyle(proto == .cdcNCM ? .green : .secondary)
                                }
                                Text(proto.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.03))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var wifiRadioSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("板载 Wi-Fi 模块（AP 热点 / STA 搜网客户端）")
                        .font(.headline)
                    Text("当前状态：\(stick.wifiRole.rawValue)\(stick.connectedSTASSID.isEmpty ? "" : " · 已连 \(stick.connectedSTASSID)")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $wifiTab) {
                    Text("热点 AP").tag(0)
                    Text("搜网客户端 (STA)").tag(1)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            if wifiTab == 0 {
                hotspotAPBody
            } else {
                wifiClientSTABody
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private var hotspotAPBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("开启 2.4 GHz 热点", isOn: Binding(
                    get: { stick.hotspot.enabled },
                    set: { _ in store.toggleHotspot(for: stick.id) }
                ))
                .toggleStyle(.switch)
                Spacer()
                Text("信道 \(stick.hotspot.channel) · \(stick.wifiIP)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("热点名称 (SSID)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .trailing)
                    TextField("SSID", text: $ssidDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                }

                GridRow {
                    Text("热点密码")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .trailing)
                    HStack(spacing: 8) {
                        Group {
                            if showPassword {
                                TextField("留空保持原密码（至少 8 位）", text: $passwordDraft)
                            } else {
                                SecureField("留空保持原密码（至少 8 位）", text: $passwordDraft)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)

                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)

                        Button("保存热点配置") {
                            store.applyHotspotConfig(
                                for: stick.id,
                                ssid: ssidDraft,
                                password: passwordDraft,
                                channel: stick.hotspot.channel
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            if !stick.hotspot.connectedClients.isEmpty {
                Divider()
                Text("已接入设备（\(stick.hotspot.connectedClients.count)）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(stick.hotspot.connectedClients) { client in
                    HStack {
                        Label(client.name, systemImage: "iphone")
                            .font(.subheadline)
                        Spacer()
                        Text(client.ipAddress)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private var wifiClientSTABody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("让棒子作为 2.4 GHz Wi-Fi 网卡扫描并连接附近无线网络（扫描时会短暂暂停热点）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.scanWiFiNetworks(for: stick.id)
                } label: {
                    if store.isScanningWiFi {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("扫描附近 Wi-Fi", systemImage: "wifi")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isScanningWiFi)
            }

            if store.scannedWiFiNetworks.isEmpty {
                Text("点击右上角「扫描附近 Wi-Fi」实时搜索周边 2.4 GHz 信号。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 6) {
                    ForEach(store.scannedWiFiNetworks) { net in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "wifi")
                                    .foregroundStyle(net.inUse ? .green : .blue)
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 6) {
                                        Text(net.ssid)
                                            .font(.subheadline.weight(.medium))
                                        if net.inUse {
                                            Text("已连接")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    Text("信号 \(net.signal)% · 信道 \(net.channel) · \(net.security)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(connectingSSID == net.ssid ? "收起" : "连接") {
                                    if connectingSSID == net.ssid {
                                        connectingSSID = nil
                                    } else {
                                        connectingSSID = net.ssid
                                        staPasswordDraft = ""
                                    }
                                }
                                .controlSize(.small)
                            }

                            if connectingSSID == net.ssid {
                                HStack(spacing: 8) {
                                    SecureField("输入 Wi-Fi 密码（开放网络留空）", text: $staPasswordDraft)
                                        .textFieldStyle(.roundedBorder)
                                    Button("确认连接") {
                                        store.connectWiFiSTA(for: stick.id, ssid: net.ssid, password: staPasswordDraft)
                                        connectingSSID = nil
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.035)))
                    }
                }
            }
        }
    }

    private var cellularSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("蜂窝网络、SIM 软切与 APN")
                .font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("SIM 通路切换")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("", selection: Binding(
                            get: { stick.activeSIMSlot },
                            set: { store.switchSIMSlot($0, for: stick.id) }
                        )) {
                            Text("外置实体 SIM 卡槽").tag(1)
                            Text("板载贴片卡 (电信 MFF2)").tag(2)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 320)
                        .disabled(!stick.supportsDualSIMSwitch)

                        Text("通过板载 sim:en/sel/sel2 GPIO 硬件切换并重启 ModemManager（板载芯片为普通电信 MFF2 物联网卡，非可写 eUICC）。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                GridRow {
                    Text("接入点 (APN)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .trailing)
                    HStack {
                        TextField("例如 3gnet / cmnet / ctnet", text: $apnDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)
                        Button("应用") {
                            store.applyAPN(for: stick.id, apn: apnDraft)
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private func routingModeButton(_ mode: HomeRoutingMode, splitDisabled: Bool) -> some View {
        let isSplit = (mode == .splitHomeOnly)
        let disabled = isSplit && splitDisabled
        let selected = (draftRoutingMode == mode) && !disabled
        let iconName = isSplit ? "house.and.flag.fill" : "antenna.radiowaves.left.and.right"
        let iconColor: Color = disabled ? .secondary : (selected ? .blue : .secondary)
        let subtitle = disabled ? "Mac 未连 Wi-Fi，当前不可选" : (isSplit ? "仅回家网段走棒子，公网走 Wi-Fi" : "Mac 全部流量交给棒子 4G")
        let subColor: Color = disabled ? .orange : .secondary
        let fillColor: Color = selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(disabled ? 0.025 : 0.04)
        let strokeColor: Color = selected ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08)

        return Button {
            draftRoutingMode = mode
        } label: {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(mode.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(disabled ? Color.secondary : Color.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(subColor)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : (disabled ? "lock.fill" : "circle"))
                    .foregroundStyle(selected ? Color.blue : Color.secondary.opacity(0.45))
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fillColor))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(strokeColor, lineWidth: selected ? 1.3 : 0.75))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.62 : 1.0)
    }

    private func wireGuardModeButton(_ mode: WireGuardEgressMode) -> some View {
        let selected = (stick.wgEgressMode == mode)
        let needsConfig = (mode != .off && !stick.wgConfigured && stick.isLiveHardware && !store.demoModeEnabled)
        let accent: Color = (mode == .globalHome) ? .purple : .blue
        let iconName = (mode == .off) ? "cellularbars" : ((mode == .homeOnly) ? "house.fill" : "globe.asia.australia.fill")
        let subtitle = (mode == .off) ? "纯 4G 直出，不回家" : ((mode == .homeOnly) ? "172 回家 + 公网直出 4G" : "全流量借道家里科学上网")
        let fillColor: Color = selected ? accent.opacity(0.11) : Color(nsColor: .controlBackgroundColor)
        let strokeColor: Color = selected ? accent.opacity(0.55) : Color.primary.opacity(0.08)

        return Button {
            store.setWireGuardEgressMode(mode, for: stick.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: iconName)
                        .foregroundStyle(selected ? accent : .secondary)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? accent : .secondary.opacity(0.4))
                }
                Text(mode.rawValue)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fillColor))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(strokeColor, lineWidth: selected ? 1.4 : 0.75))
        }
        .buttonStyle(.plain)
        .disabled(store.isBusyAction || needsConfig)
        .opacity(needsConfig ? 0.55 : 1.0)
    }

    private func addSubnet() {
        let val = subnetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !val.isEmpty, val.contains("/") else {
            store.showToast("请输入标准 CIDR 网段，例如 192.168.10.0/24")
            return
        }
        if !draftSubnets.contains(val) {
            draftSubnets.append(val)
        }
        subnetInput = ""
    }

    private func addPreset(_ cidr: String) {
        if !draftSubnets.contains(cidr) {
            draftSubnets.append(cidr)
        }
    }

    private func syncDrafts() {
        apnDraft = stick.apn == "未配置" ? "" : stick.apn
        ssidDraft = stick.hotspot.ssid
        passwordDraft = stick.hotspot.password
        draftSubnets = stick.homeSubnets
        draftRoutingMode = (!store.macWiFiOnline && !store.demoModeEnabled) ? .full4GAndHome : stick.homeRoutingMode
        draftHomeDNS = stick.homeDNSServer
        draftHomeSuffixes = stick.homeDNSSuffixes.joined(separator: ", ")
        draftWGConfig = stick.wgConfigPreview
        wifiTab = (stick.wifiRole == .clientSTA) ? 1 : 0
    }
}
