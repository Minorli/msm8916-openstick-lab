import SwiftUI

struct ModesNetworkView: View {
    @Bindable var store: StickStore
    let stick: StickDevice

    @State private var apnDraft: String = ""
    @State private var ssidDraft: String = ""
    @State private var passwordDraft: String = ""
    @State private var channelDraft: Int = 6
    @State private var showPassword: Bool = false

    @State private var wifiTab: Int = 0
    @State private var connectingSSID: String?
    @State private var staPasswordDraft: String = ""

    @State private var subnetInput: String = ""
    @State private var draftSubnets: [String] = []
    @State private var draftRoutingMode: HomeRoutingMode = .splitHomeOnly
    @State private var draftHomeDNS: String = ""
    @State private var draftHomeSuffixes: String = ""
    @State private var draftWGConfig: String = ""
    @State private var showWGEditor: Bool = false
    @State private var showUSBProtocols: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                workModeSection
                wireGuardSection
                homeSplitRoutingSection
                cellularSection
                wifiRadioSection
                usbProtocolSection
            }
            .padding(20)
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

    // MARK: - 1. Work Mode

    private var workModeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("工作方式")
                    .font(.headline)
                Spacer()
                Text(stick.usbProtocol.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                ForEach(StickWorkMode.allCases) { mode in
                    workModeButton(mode)
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    private func workModeButton(_ mode: StickWorkMode) -> some View {
        let selected = stick.workMode == mode
        let fill: Color = selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.03)
        let stroke: Color = selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07)

        return Button {
            store.setWorkMode(mode, for: stick.id)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: mode.symbol)
                        .font(.title3)
                        .foregroundStyle(selected ? .blue : .secondary)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? .blue : .secondary.opacity(0.35))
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
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: 102, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(fill))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(stroke, lineWidth: selected ? 1.25 : 0.75))
        }
        .buttonStyle(.plain)
        .disabled(store.isBusyAction)
    }

    // MARK: - 2. WireGuard Egress

    private var wireGuardSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Text("WireGuard 隧道")
                        .font(.headline)
                    Text(stick.wgEgressMode.rawValue)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(wgBadgeColor.opacity(0.14)))
                        .foregroundStyle(wgBadgeColor)
                }
                Spacer()
                Button(showWGEditor ? "收起配置" : "配置") {
                    if !showWGEditor && !stick.wgConfigPreview.isEmpty {
                        draftWGConfig = stick.wgConfigPreview
                    }
                    showWGEditor.toggle()
                }
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                ForEach(WireGuardEgressMode.allCases) { mode in
                    wireGuardModeButton(mode)
                }
            }

            Text(stick.wgInstalled ? stick.wgEgressMode.detail : "设备尚未安装 wireguard-tools。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if showWGEditor {
                TextEditor(text: $draftWGConfig)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 140)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12), lineWidth: 0.75))

                HStack {
                    Text("保留 <KEEP_EXISTING_PRIVATE_KEY> 可仅更新对端参数，不覆盖原私钥。")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("保存配置") {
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

    private var wgBadgeColor: Color {
        switch stick.wgEgressMode {
        case .globalHome: return .purple
        case .homeOnly: return .green
        case .off: return .secondary
        }
    }

    private func wireGuardModeButton(_ mode: WireGuardEgressMode) -> some View {
        let selected = (stick.wgEgressMode == mode)
        let needsConfig = (mode != .off && !stick.wgConfigured && stick.isLiveHardware && !store.demoModeEnabled)
        let accent: Color = (mode == .globalHome) ? .purple : .blue
        let iconName = (mode == .off) ? "cellularbars" : ((mode == .homeOnly) ? "house.fill" : "globe")
        let subtitle: String
        switch mode {
        case .off: subtitle = "公网直出 4G"
        case .homeOnly: subtitle = "内网回家，公网走 4G"
        case .globalHome: subtitle = "全部流量经家中出口"
        }
        let fillColor: Color = selected ? accent.opacity(0.11) : Color.primary.opacity(0.03)
        let strokeColor: Color = selected ? accent.opacity(0.5) : Color.primary.opacity(0.07)

        return Button {
            store.setWireGuardEgressMode(mode, for: stick.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: iconName)
                        .foregroundStyle(selected ? accent : .secondary)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? accent : .secondary.opacity(0.35))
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
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(strokeColor, lineWidth: selected ? 1.25 : 0.75))
        }
        .buttonStyle(.plain)
        .disabled(store.isBusyAction || needsConfig)
        .opacity(needsConfig ? 0.52 : 1.0)
    }

    // MARK: - 3. Mac Split Routing

    private var homeSplitRoutingSection: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center) {
                HStack(spacing: 8) {
                    Text("Mac 分流路由")
                        .font(.headline)
                    if stick.mssClampingActive {
                        Text("MSS 已优化")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.green.opacity(0.13)))
                            .foregroundStyle(.green)
                    }
                }
                Spacer()
                Button("应用设置") {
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

            let splitDisabled = (!store.macWiFiOnline && !store.demoModeEnabled)
            HStack(spacing: 10) {
                ForEach(HomeRoutingMode.allCases) { mode in
                    routingModeButton(mode, splitDisabled: splitDisabled)
                }
            }

            if splitDisabled {
                Label("Mac 未连接 Wi-Fi，已锁定为全部流量以保持联网。", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Text(draftRoutingMode.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Toggle("Mac 断开 Wi-Fi 时自动切为全部流量", isOn: $store.autoSwitch4GOnWiFiLoss)
                    .toggleStyle(.switch)
                    .font(.subheadline)
                Spacer()
                Label(store.macWiFiOnline ? "Wi-Fi 在线" : "Wi-Fi 已断开", systemImage: store.macWiFiOnline ? "wifi" : "wifi.slash")
                    .font(.caption)
                    .foregroundStyle(store.macWiFiOnline ? .green : .orange)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

            HStack(spacing: 8) {
                TextField("内网网段，如 172.16.0.0/24", text: $subnetInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 250)
                    .onSubmit { addSubnet() }

                Button("添加") { addSubnet() }
                    .controlSize(.small)

                Divider().frame(height: 15)

                Button("172.16/24") { addPreset("172.16.0.0/24") }
                    .controlSize(.small)
                Button("10.8/24") { addPreset("10.8.0.0/24") }
                    .controlSize(.small)
                Button("100.64/10") { addPreset("100.64.0.0/10") }
                    .controlSize(.small)
            }

            if !draftSubnets.isEmpty {
                HStack(spacing: 8) {
                    ForEach(draftSubnets, id: \.self) { cidr in
                        HStack(spacing: 5) {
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
                        .padding(.vertical, 4)
                        .background(Capsule().fill(.blue.opacity(0.11)))
                    }
                    Spacer()
                }
            }

            Divider()

            HStack(spacing: 12) {
                Text("内网 DNS")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("如 172.16.0.1", text: $draftHomeDNS)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)
                Text("域名后缀")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("如 lan, home.arpa", text: $draftHomeSuffixes)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                Spacer()
            }

            if !store.macServiceOrder.isEmpty {
                Divider()
                HStack(spacing: 12) {
                    Text("macOS 服务顺序")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ForEach(store.macServiceOrder.prefix(3)) { item in
                        HStack(spacing: 4) {
                            Text("\(item.order).")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Text(item.serviceName)
                                .font(.caption)
                            if !item.device.isEmpty {
                                Text(item.device)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    Spacer()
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
        let iconName = isSplit ? "house.fill" : "antenna.radiowaves.left.and.right"
        let iconColor: Color = disabled ? .secondary : (selected ? .blue : .secondary)
        let subtitle = disabled ? "无 Wi-Fi 时不可用" : (isSplit ? "内网走设备，公网走 Wi-Fi" : "全部流量经由设备")
        let subColor: Color = disabled ? .orange : .secondary
        let fillColor: Color = selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(disabled ? 0.02 : 0.03)
        let strokeColor: Color = selected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07)

        return Button {
            draftRoutingMode = mode
        } label: {
            HStack(spacing: 9) {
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
                    .foregroundStyle(selected ? Color.blue : Color.secondary.opacity(0.35))
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(fillColor))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(strokeColor, lineWidth: selected ? 1.25 : 0.75))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.6 : 1.0)
    }

    // MARK: - 4. Cellular, Roaming & SIM

    private var cellularSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("蜂窝网络与漫游")
                    .font(.headline)
                Spacer()
                HStack(spacing: 6) {
                    if !stick.operatorCode.isEmpty {
                        Text(stick.operatorCode)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Text(stick.registrationLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(stick.isRoaming ? .orange : .secondary)
                }
            }

            HStack(spacing: 16) {
                Toggle("蜂窝数据", isOn: Binding(
                    get: { stick.dataAllowed },
                    set: { _ in store.toggleCellularData(for: stick.id) }
                ))
                .toggleStyle(.switch)
                .disabled(!stick.isConnected || stick.airplaneMode || stick.isSIMMissing)

                Divider().frame(height: 18)

                Toggle("数据漫游", isOn: Binding(
                    get: { stick.dataRoaming },
                    set: { _ in store.toggleDataRoaming(for: stick.id) }
                ))
                .toggleStyle(.switch)
                .disabled(!stick.isConnected)

                Spacer()
            }
            .padding(11)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

            Text("关闭蜂窝数据后仍可正常接收短信和来电；出差或境外漫游时请确认数据漫游开关状态。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("SIM 卡槽")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .trailing)
                    Picker("", selection: Binding(
                        get: { stick.activeSIMSlot },
                        set: { store.switchSIMSlot($0, for: stick.id) }
                    )) {
                        Text("外置卡槽").tag(1)
                        Text("板载贴片卡").tag(2)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 240)
                    .disabled(!stick.supportsDualSIMSwitch)
                }

                GridRow {
                    Text("APN")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .trailing)
                    HStack(spacing: 8) {
                        TextField("留空自动识别", text: $apnDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 180)
                        Button("保存") {
                            store.applyAPN(for: stick.id, apn: apnDraft)
                        }
                        .controlSize(.small)

                        Divider().frame(height: 15)

                        Button("自动") {
                            apnDraft = ""
                            store.applyAPN(for: stick.id, apn: "")
                        }
                        .controlSize(.small)
                        Button("3gnet") {
                            apnDraft = "3gnet"
                            store.applyAPN(for: stick.id, apn: "3gnet")
                        }
                        .controlSize(.small)
                        Button("cmnet") {
                            apnDraft = "cmnet"
                            store.applyAPN(for: stick.id, apn: "cmnet")
                        }
                        .controlSize(.small)
                        Button("ctnet") {
                            apnDraft = "ctnet"
                            store.applyAPN(for: stick.id, apn: "ctnet")
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    // MARK: - 5. Wi-Fi

    private var wifiRadioSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wi-Fi")
                        .font(.headline)
                    Text("\(stick.wifiRole.rawValue)\(stick.connectedSTASSID.isEmpty ? "" : " · \(stick.connectedSTASSID)")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $wifiTab) {
                    Text("热点").tag(0)
                    Text("客户端").tag(1)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 170)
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

            if stick.isConnected && stick.wifiRole == .hotspotAP && !stick.hotspotFingerprint.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Label("热点管理   https://\(stick.wifiIP):17943", systemImage: "lock.shield")
                        .textSelection(.enabled)
                    Text("自签名证书 SHA-256  ·  输入 PIN 前核对指纹")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(stick.hotspotFingerprint).font(.caption.monospaced()).textSelection(.enabled)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("网络名称")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .trailing)
                    HStack(spacing: 10) {
                        TextField("SSID", text: $ssidDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 210)
                        Text("信道")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("", selection: $channelDraft) {
                            ForEach(1...11, id: \.self) { ch in
                                Text("\(ch)").tag(ch)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 68)
                        Text("1–11 全球通用")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                GridRow {
                    Text("密码")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .trailing)
                    HStack(spacing: 8) {
                        Group {
                            if showPassword {
                                TextField("留空保持不变（至少 8 位）", text: $passwordDraft)
                            } else {
                                SecureField("留空保持不变（至少 8 位）", text: $passwordDraft)
                            }
                        }
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 210)

                        Button {
                            showPassword.toggle()
                        } label: {
                            Image(systemName: showPassword ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)

                        Button("保存") {
                            store.applyHotspotConfig(
                                for: stick.id,
                                ssid: ssidDraft,
                                password: passwordDraft,
                                channel: channelDraft
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            if !stick.hotspot.connectedClients.isEmpty {
                Divider()
                Text("已连接设备（\(stick.hotspot.connectedClients.count)）")
                    .font(.caption.weight(.medium))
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
                }
            }
        }
    }

    private var wifiClientSTABody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("扫描并加入附近 2.4 GHz 无线网络，扫描期间热点将暂时暂停。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.scanWiFiNetworks(for: stick.id)
                } label: {
                    if store.isScanningWiFi {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("扫描", systemImage: "wifi")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isScanningWiFi)
            }

            if store.scannedWiFiNetworks.isEmpty {
                Text("点击「扫描」查看周边网络。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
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
                                Button(connectingSSID == net.ssid ? "取消" : "连接") {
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
                                    SecureField("密码（开放网络留空）", text: $staPasswordDraft)
                                        .textFieldStyle(.roundedBorder)
                                    Button("加入") {
                                        store.connectWiFiSTA(for: stick.id, ssid: net.ssid, password: staPasswordDraft)
                                        connectingSSID = nil
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))
                    }
                }
            }
        }
    }

    // MARK: - 6. USB Protocol (Collapsible)

    private var usbProtocolSection: some View {
        DisclosureGroup(isExpanded: $showUSBProtocols) {
            VStack(spacing: 8) {
                ForEach(USBProtocolMode.allCases.filter { $0 != .adbOnly }) { proto in
                    let selected = stick.usbProtocol == proto
                    Button {
                        store.setUSBProtocol(proto, for: stick.id)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(selected ? .blue : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(proto.displayName)
                                        .font(.subheadline.weight(.medium))
                                    Text(proto.badge)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Capsule().fill(proto == .cdcNCM ? Color.green.opacity(0.14) : Color.secondary.opacity(0.1)))
                                        .foregroundStyle(proto == .cdcNCM ? .green : .secondary)
                                }
                                Text(proto.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Color.accentColor.opacity(0.09) : Color.primary.opacity(0.025)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 10)
        } label: {
            HStack {
                Text("USB 网卡协议")
                    .font(.headline)
                Spacer()
                Text(stick.usbProtocol.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .background(NativeCardBackground())
    }

    // MARK: - Helpers

    private func addSubnet() {
        let val = subnetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !val.isEmpty, val.contains("/") else {
            store.showToast("请输入标准 CIDR 网段，如 172.16.0.0/24")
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
        apnDraft = (stick.apn == "未配置" || stick.apn == "自动") ? "" : stick.apn
        ssidDraft = stick.hotspot.ssid
        passwordDraft = stick.hotspot.password
        channelDraft = min(11, max(1, stick.hotspot.channel))
        draftSubnets = stick.homeSubnets
        draftRoutingMode = (!store.macWiFiOnline && !store.demoModeEnabled) ? .full4GAndHome : stick.homeRoutingMode
        draftHomeDNS = stick.homeDNSServer
        draftHomeSuffixes = stick.homeDNSSuffixes.joined(separator: ", ")
        draftWGConfig = stick.wgConfigPreview
        wifiTab = (stick.wifiRole == .clientSTA) ? 1 : 0
    }
}
