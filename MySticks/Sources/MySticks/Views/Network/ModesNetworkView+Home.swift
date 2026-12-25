import SwiftUI

extension ModesNetworkView {
    // MARK: - 2. WireGuard Egress

    var wireGuardSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Text(L("WireGuard 隧道", "WireGuard Tunnel"))
                        .font(.headline)
                    Text(stick.wgEgressMode.shortLabel)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(wgBadgeColor.opacity(0.14)))
                        .foregroundStyle(wgBadgeColor)
                }
                Spacer()
                Button(showWGEditor ? L("收起配置", "Hide Config") : L("配置", "Configure")) {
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

            Text(stick.wgInstalled ? stick.wgEgressMode.detail : L("设备尚未安装 wireguard-tools。", "wireguard-tools is not installed on the stick."))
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
                    Text(L("保留 <KEEP_EXISTING_PRIVATE_KEY> 可仅更新对端参数，不覆盖原私钥。", "Keep <KEEP_EXISTING_PRIVATE_KEY> to update peer settings without overwriting the private key."))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button(L("保存配置", "Save Config")) {
                        store.saveWireGuard(config: draftWGConfig, enabled: nil, for: stick.id)
                        showWGEditor = false
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .cardStyle()
    }

    var wgBadgeColor: Color {
        switch stick.wgEgressMode {
        case .globalHome: return .purple
        case .homeOnly: return .green
        case .off: return .secondary
        }
    }

    func wireGuardModeButton(_ mode: WireGuardEgressMode) -> some View {
        let selected = (stick.wgEgressMode == mode)
        let needsConfig = (mode != .off && !stick.wgConfigured && stick.isLiveHardware && !store.demoModeEnabled)
        let accent: Color = (mode == .globalHome) ? .purple : .blue
        let iconName = (mode == .off) ? "cellularbars" : ((mode == .homeOnly) ? "house.fill" : "globe")
        let subtitle: String
        switch mode {
        case .off: subtitle = L("公网直出 4G", "Direct 4G egress")
        case .homeOnly: subtitle = L("内网回家，公网走 4G", "Home LAN via WG, internet via 4G")
        case .globalHome: subtitle = L("全部流量经家中出口", "All traffic exits at home")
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
                Text(mode.shortLabel)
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

    var homeSplitRoutingSection: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center) {
                HStack(spacing: 8) {
                    Text(L("Mac 分流路由", "Mac Split Routing"))
                        .font(.headline)
                    let isLiveFull = (stick.homeRoutingMode == .full4GAndHome)
                    Text(isLiveFull ? L("棒端生效：全部流量", "Live: Full 4G") : L("棒端生效：仅内网分流", "Live: Split"))
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill((isLiveFull ? Color.blue : Color.green).opacity(0.14)))
                        .foregroundStyle(isLiveFull ? .blue : .green)
                    if stick.mssClampingActive {
                        Text(L("MSS 已优化", "MSS Clamped"))
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.green.opacity(0.13)))
                            .foregroundStyle(.green)
                    }
                }
                Spacer()
                if draftRoutingMode != stick.homeRoutingMode {
                    Text(L("未应用", "Unsaved"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                Button(L("应用设置", "Apply")) {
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

            let splitDisabled = (!store.macWiFiAssociated && !store.demoModeEnabled)
            if !store.macWiFiOnline && stick.homeRoutingMode == .splitHomeOnly && !store.demoModeEnabled {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.macWiFiAssociated
                             ? L("Mac Wi-Fi 已连接但无外网（\(store.macWiFiL3State.label)），棒端仍为「仅内网分流」", "Mac Wi-Fi has no internet (\(store.macWiFiL3State.label)), but stick is in Split mode")
                             : L("Mac 已断开 Wi-Fi，但棒端当前仍为「仅内网分流」", "Mac Wi-Fi is off, but stick is still in Split mode"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(L("棒端尚未下发默认网关，电脑此时无法访问公网。请点击右侧立即切换。", "No default gateway is advertised over USB yet. Click to switch to Full 4G now."))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("立即切为全部流量", "Switch to Full 4G")) {
                        draftRoutingMode = .full4GAndHome
                        store.switchMacRoutingMode(.full4GAndHome, for: stick.id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(store.isBusyAction)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.orange.opacity(0.1)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.orange.opacity(0.35), lineWidth: 0.75))
            }

            HStack(spacing: 10) {
                ForEach(HomeRoutingMode.allCases) { mode in
                    routingModeButton(mode, splitDisabled: splitDisabled)
                }
            }

            if splitDisabled && stick.homeRoutingMode == .full4GAndHome {
                Label(L("Mac 未连接 Wi-Fi，棒端已处于全部流量模式。", "Mac Wi-Fi is offline; stick is actively in Full 4G mode."), systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.blue)
            } else if !splitDisabled {
                Text(draftRoutingMode.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text(L("Mac 断开 Wi-Fi 时自动切为全部流量：\(store.autoFailoverEnabled(for: stick.id) ? "开" : "关")", "Auto-failover to Full 4G when Mac loses Wi-Fi: \(store.autoFailoverEnabled(for: stick.id) ? "On" : "Off")"))
                    .font(.subheadline)
                Button(L("在出行中设置", "Configure in Travel")) { store.selectedSection = .travel }
                    .buttonStyle(.link)
                    .font(.caption)
                Spacer()
                Label(store.macWiFiL3State.label, systemImage: store.macWiFiL3State.symbol)
                    .font(.caption)
                    .foregroundStyle(store.macWiFiOnline ? .green : .orange)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.03)))

            HStack(spacing: 8) {
                TextField(L("内网网段，如 172.16.0.0/24", "Home subnet, e.g. 172.16.0.0/24"), text: $subnetInput)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 250)
                    .onSubmit { addSubnet() }

                Button(L("添加", "Add")) { addSubnet() }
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
                Text(L("内网 DNS", "Home DNS"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L("如 172.16.0.1", "e.g. 172.16.0.1"), text: $draftHomeDNS)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)
                Text(L("域名后缀", "Search Domains"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField(L("如 lan, home.arpa", "e.g. lan, home.arpa"), text: $draftHomeSuffixes)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                Spacer()
            }

            if !store.macServiceOrder.isEmpty {
                Divider()
                HStack(spacing: 12) {
                    Text(L("macOS 服务顺序", "macOS Service Order"))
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
        .cardStyle()
    }

    func routingModeButton(_ mode: HomeRoutingMode, splitDisabled: Bool) -> some View {
        let isSplit = (mode == .splitHomeOnly)
        let disabled = isSplit && splitDisabled
        let selected = (draftRoutingMode == mode) && !disabled
        let iconName = isSplit ? "house.fill" : "antenna.radiowaves.left.and.right"
        let iconColor: Color = disabled ? .secondary : (selected ? .blue : .secondary)
        let subtitle = disabled
            ? L("无 Wi-Fi 时不可用", "Unavailable without Wi-Fi")
            : (isSplit ? L("内网走设备，公网走 Wi-Fi", "Home via stick, internet via Wi-Fi") : L("全部流量经由设备", "All traffic via stick"))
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
                    Text(mode.title)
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

    // MARK: - Helpers

    func addSubnet() {
        let val = subnetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !val.isEmpty, val.contains("/") else {
            store.showToast(L("请输入标准 CIDR 网段，如 172.16.0.0/24", "Enter a valid CIDR subnet, e.g. 172.16.0.0/24"))
            return
        }
        if !draftSubnets.contains(val) {
            draftSubnets.append(val)
        }
        subnetInput = ""
    }

    func addPreset(_ cidr: String) {
        if !draftSubnets.contains(cidr) {
            draftSubnets.append(cidr)
        }
    }
}
