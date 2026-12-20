import SwiftUI

extension ModesNetworkView {
    // MARK: - 2. WireGuard Egress

    var wireGuardSection: some View {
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

    var homeSplitRoutingSection: some View {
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
                Text("Mac 断开 Wi-Fi 时自动切为全部流量：\(store.autoFailoverEnabled(for: stick.id) ? "开" : "关")")
                    .font(.subheadline)
                Button("在出行中设置") { store.selectedSection = .travel }
                    .buttonStyle(.link)
                    .font(.caption)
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
        .cardStyle()
    }

    func routingModeButton(_ mode: HomeRoutingMode, splitDisabled: Bool) -> some View {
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

    // MARK: - Helpers

    func addSubnet() {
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

    func addPreset(_ cidr: String) {
        if !draftSubnets.contains(cidr) {
            draftSubnets.append(cidr)
        }
    }
}
