import SwiftUI

extension ModesNetworkView {
    // MARK: - 5. Wi-Fi

    var wifiRadioSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wi-Fi")
                        .font(.headline)
                    Text("\(stick.wifiRole.title)\(stick.connectedSTASSID.isEmpty ? "" : " · \(stick.connectedSTASSID)")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("", selection: $wifiTab) {
                    Text(L("热点", "Hotspot")).tag(0)
                    Text(L("客户端", "Client")).tag(1)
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
        .cardStyle()
    }

    var hotspotAPBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle(L("开启 2.4 GHz 热点", "Enable 2.4 GHz Hotspot"), isOn: Binding(
                    get: { stick.hotspot.enabled },
                    set: { _ in store.toggleHotspot(for: stick.id) }
                ))
                .toggleStyle(.switch)
                Spacer()
                Text(L("信道 \(stick.hotspot.channel) · \(stick.wifiIP)", "Ch \(stick.hotspot.channel) · \(stick.wifiIP)"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if stick.isConnected && stick.wifiRole == .hotspotAP && !stick.hotspotFingerprint.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Label(L("热点管理   https://\(stick.wifiIP):17943", "Web Console   https://\(stick.wifiIP):17943"), systemImage: "lock.shield")
                        .textSelection(.enabled)
                    Text(L("自签名证书 SHA-256  ·  输入 PIN 前核对指纹", "Self-signed TLS SHA-256  ·  Verify fingerprint before entering PIN"))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(stick.hotspotFingerprint).font(.caption.monospaced()).textSelection(.enabled)
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text(L("网络名称", "SSID"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .trailing)
                    HStack(spacing: 10) {
                        TextField("SSID", text: $ssidDraft)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 210)
                        Text(L("信道", "Channel"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("", selection: $channelDraft) {
                            ForEach(1...11, id: \.self) { ch in
                                Text("\(ch)").tag(ch)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 68)
                        Text(L("1–11 全球通用", "1–11 Worldwide"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                GridRow {
                    Text(L("密码", "Password"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 90, alignment: .trailing)
                    HStack(spacing: 8) {
                        Group {
                            if showPassword {
                                TextField(L("留空保持不变（至少 8 位）", "Keep current if empty (8+ chars)"), text: $passwordDraft)
                            } else {
                                SecureField(L("留空保持不变（至少 8 位）", "Keep current if empty (8+ chars)"), text: $passwordDraft)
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

                        Button(L("保存", "Save")) {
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

            if stick.isLiveHardware && stick.supports("lab.net_guard") {
                Divider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("热点访客限速", "Hotspot Guest Speed Cap"))
                            .font(.subheadline)
                        Text(stick.nftAvailable
                             ? L("限制热点客户端总转发速率，防止他人后台下载吸干 4G 流量。", "Throttle aggregate hotspot client throughput to protect your cellular quota.")
                             : L("需棒内安装 nftables 后生效。", "Requires nftables on the stick."))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker(L("限速", "Limit"), selection: Binding(
                        get: { stick.hotspotLimitMbps },
                        set: { store.setHotspotLimit($0, for: stick.id) }
                    )) {
                        Text(L("不限速", "Unlimited")).tag(0)
                        Text("2 Mbps").tag(2)
                        Text("5 Mbps").tag(5)
                        Text("10 Mbps").tag(10)
                        Text("20 Mbps").tag(20)
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    .disabled(!stick.nftAvailable || store.isBusyAction)
                }
            }

            if !stick.hotspot.connectedClients.isEmpty {
                Divider()
                Text(L("已连接设备（\(stick.hotspot.connectedClients.count)）", "Connected Devices (\(stick.hotspot.connectedClients.count))"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ForEach(stick.hotspot.connectedClients) { client in
                    HStack(spacing: 8) {
                        Label(client.name, systemImage: client.blocked ? "hand.raised.slash.fill" : "iphone")
                            .font(.subheadline)
                            .foregroundStyle(client.blocked ? .red : .primary)
                        Spacer()
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(client.ipAddress)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            let totalBytes = client.rxBytes &+ client.txBytes
                            if !client.mac.isEmpty || totalBytes > 0 {
                                let traffic = totalBytes > 0 ? " · \(StickDevice.formatDataAmount(mb: Double(totalBytes) / 1_048_576.0))" : ""
                                let rssi = client.signalRSSI < 0 ? " · \(client.signalRSSI) dBm" : ""
                                Text("\(client.mac)\(rssi)\(traffic)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        if !client.mac.isEmpty && stick.nftAvailable && stick.supports("lab.net_guard") {
                            if client.blocked {
                                Button(L("解除", "Unblock")) { store.unblockHotspotMAC(client.mac, for: stick.id) }
                                    .controlSize(.mini)
                                    .disabled(store.isBusyAction)
                            } else {
                                Button(L("拉黑", "Block")) { store.blockHotspotMAC(client.mac, for: stick.id) }
                                    .controlSize(.mini)
                                    .tint(.red)
                                    .disabled(store.isBusyAction)
                            }
                        }
                    }
                }
            }

            if !stick.blockedMACs.isEmpty {
                Divider()
                Text(L("已拉黑设备（\(stick.blockedMACs.count)）", "Blocked Devices (\(stick.blockedMACs.count))"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                ForEach(stick.blockedMACs, id: \.self) { mac in
                    HStack {
                        Text(mac).font(.caption.monospaced())
                        Spacer()
                        Button(L("解除拉黑", "Unblock")) { store.unblockHotspotMAC(mac, for: stick.id) }
                            .controlSize(.mini)
                            .disabled(store.isBusyAction)
                    }
                }
            }
        }
    }

    var wifiClientSTABody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("扫描并加入附近 2.4 GHz 无线网络，扫描期间热点将暂时暂停。", "Scan and join a nearby 2.4 GHz Wi-Fi network. Hotspot pauses briefly while scanning."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.scanWiFiNetworks(for: stick.id)
                } label: {
                    if store.isScanningWiFi {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(L("扫描", "Scan"), systemImage: "wifi")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isScanningWiFi)
            }

            if store.scannedWiFiNetworks.isEmpty {
                Text(L("点击「扫描」查看周边网络。", "Click Scan to discover nearby networks."))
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
                                            Text(L("已连接", "Connected"))
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.green)
                                        }
                                    }
                                    Text(L("信号 \(net.signal)% · 信道 \(net.channel) · \(net.security)", "Signal \(net.signal)% · Ch \(net.channel) · \(net.security)"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(connectingSSID == net.ssid ? L("取消", "Cancel") : L("连接", "Connect")) {
                                    if connectingSSID == net.ssid {
                                        connectingSSID = nil
                                    } else {
                                        connectingSSID = net.ssid
                                        staPasswordDraft = ""
                                        showSTAPassword = false
                                    }
                                }
                                .controlSize(.small)
                            }

                            if connectingSSID == net.ssid {
                                HStack(spacing: 8) {
                                    Group {
                                        if showSTAPassword {
                                            TextField(L("密码（开放网络留空）", "Password (leave empty if open)"), text: $staPasswordDraft)
                                        } else {
                                            SecureField(L("密码（开放网络留空）", "Password (leave empty if open)"), text: $staPasswordDraft)
                                        }
                                    }
                                    .textFieldStyle(.roundedBorder)

                                    Button {
                                        showSTAPassword.toggle()
                                    } label: {
                                        Image(systemName: showSTAPassword ? "eye.slash" : "eye")
                                    }
                                    .buttonStyle(.borderless)
                                    .help(showSTAPassword ? L("隐藏密码", "Hide Password") : L("显示密码", "Show Password"))

                                    Button(L("加入", "Join")) {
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
}
