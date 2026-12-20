import SwiftUI

extension ModesNetworkView {
    // MARK: - 5. Wi-Fi

    var wifiRadioSection: some View {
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
        .cardStyle()
    }

    var hotspotAPBody: some View {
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

            if stick.isLiveHardware && stick.supports("lab.net_guard") {
                Divider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("热点访客限速")
                            .font(.subheadline)
                        Text(stick.nftAvailable ? "限制热点客户端总转发速率，防止他人后台下载吸干 4G 流量。" : "需棒内安装 nftables 后生效。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("限速", selection: Binding(
                        get: { stick.hotspotLimitMbps },
                        set: { store.setHotspotLimit($0, for: stick.id) }
                    )) {
                        Text("不限速").tag(0)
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
                Text("已连接设备（\(stick.hotspot.connectedClients.count)）")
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
                                Button("解除") { store.unblockHotspotMAC(client.mac, for: stick.id) }
                                    .controlSize(.mini)
                                    .disabled(store.isBusyAction)
                            } else {
                                Button("拉黑") { store.blockHotspotMAC(client.mac, for: stick.id) }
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
                Text("已拉黑设备（\(stick.blockedMACs.count)）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.red)
                ForEach(stick.blockedMACs, id: \.self) { mac in
                    HStack {
                        Text(mac).font(.caption.monospaced())
                        Spacer()
                        Button("解除拉黑") { store.unblockHotspotMAC(mac, for: stick.id) }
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
                                        showSTAPassword = false
                                    }
                                }
                                .controlSize(.small)
                            }

                            if connectingSSID == net.ssid {
                                HStack(spacing: 8) {
                                    Group {
                                        if showSTAPassword {
                                            TextField("密码（开放网络留空）", text: $staPasswordDraft)
                                        } else {
                                            SecureField("密码（开放网络留空）", text: $staPasswordDraft)
                                        }
                                    }
                                    .textFieldStyle(.roundedBorder)

                                    Button {
                                        showSTAPassword.toggle()
                                    } label: {
                                        Image(systemName: showSTAPassword ? "eye.slash" : "eye")
                                    }
                                    .buttonStyle(.borderless)
                                    .help(showSTAPassword ? "隐藏密码" : "显示密码")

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
}
