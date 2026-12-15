# MySticks & stickd 迭代路线图与验收记录

> **2026-12-15 · 1.0.0** 已通过 Mac 应用将 1917 从 0.8.0 升至 1.0.0。[发布与验收记录](../docs/RELEASE_1.0.md)包含复测命令和未验证范围。

> **历史记录（2026-12-14）**：下方 P0、P1、P2 共 9 项能力已全部实现并通过单元测试，且已在 `1917` 与 `1679` 两只实机上完成 `stickd v0.5.0` 自动升级、RTC 对时、基带冷备份、闪存延寿、热点 PIN 保护与 TCP MSS 验收。
>
> **下一阶段待办（插卡与二期内核）**：
> - [ ] 外置卡槽插入正规手机 SIM 卡或消费级可写 eUICC（9eSIM / ESTKme），实测 4G 拨号、WireGuard 回家全链路、中英文短信收发与 Bark 推送；
> - [ ] 验证 `CDC NCM + ADB` 睡眠唤醒稳定性后，一键固化为开机默认模式；
> - [ ] 实测 VoLTE 呼叫信令，核对 PCB 丝印后评估编译开启 `CONFIG_SND_SOC_QCOM` + `q6voice` 音频补丁的内核以打通 Mac `CoreAudio` / Homelab SIP 双向高清通话。

---

## P0：防变砖、防死锁与安全底线（最高优先级）

### 1. 无电池 RTC 时钟漂移修复（解决 WireGuard 握手死锁与 TLS 证书失效）
- **实机现状**：棒子无 RTC 电池，`1917` 实测 `RTC time: 1970-01-01`，`System clock synchronized: no`，系统时间存在数小时偏差。会导致棒内 WireGuard 因 TAI64N 防重放时间戳过期静默拒绝握手，以及 HTTPS / `lpac` eSIM SM-DP+ 证书校验失败。
- **实现要求**：
  - `stickd` 新增 `POST /api/v1/system/time`（接收 UTC Unix 时间戳，当本地未完成 NTP 同步或偏差 >5 秒时调用 `date -u -s @<ts>` 校准时间）。
  - `MySticks` 每次连接上棒子时自动检测时间差，偏差 >5 秒静默下发 Mac 当前准确时间完成秒级对时。
  - `stickd` 启动时若无主机连接且网络就绪，支持向纯 IP NTP 服务器同步时间（不依赖尚未就绪的隧道 DNS）。

### 2. 基带射频校准分区本地冷备份 + eMMC 闪存延寿保护
- **实机现状**：
  - `/dev/disk/by-partlabel/` 下存在单板唯一配对的 `modemst1`、`modemst2`、`fsg`、`fsc` 分区；4G 弱信号发射峰值电流达 1.1A–1.3A，意外掉电若损坏 `modemst1/2` 且无备份会导致蜂窝永久失效。
  - `systemd-journald` 当前未配置 `Storage=volatile`，已在 eMMC 上写入 16.3 MB 持久化日志，7×24 常驻会加速低端 eMMC 磨损。
- **实现要求**：
  - **一键基带备份保险箱（`MySticks` 实验室页）**：按 eMMC 序列号（`boardID`）将 `fsg`、`fsc`、`modemst1`、`modemst2` 导出至 Mac 本地目录 `~/Library/Application Support/MySticks/Backups/<boardID>/`（严禁放入 Git 仓库目录），生成 `SHA256SUMS.txt` 并在 UI 显示「已备份 / 未备份」状态。
  - **eMMC 闪存延寿开关（`stickd` `/api/v1/system/flash-guard`）**：一键配置 `/etc/systemd/journald.conf.d/mysticks-volatile.conf`（`Storage=volatile`, `RuntimeMaxUse=16M`）并重启 `systemd-journald`，将日常系统日志全部收进内存 `tmpfs`。

### 3. 热点侧 Web 管理台 PIN / Token 鉴权与默认弱口令提醒
- **实机现状**：`http://10.42.0.1:17917/` 已屏蔽公网 `wwan0`，但出差分享热点给他人连接时，同局域网客户端打开网页无需鉴权即可查看短信、切卡、改路由。
- **实现要求**：
  - `stickd` 对来自 `10.42.0.0/24`（`wlan0`）的请求启用轻量管理 PIN / Bearer Token 鉴权（`127.0.0.1` 回环或携带已配对 Header 的 `MySticks.app` 免输 PIN；Web 端首次弹出简洁 PIN 输入框，存于 `localStorage`）；PIN 配置保存在 `/opt/mysticks/config.json`（权限 `0600`），可在 `MySticks.app` 中查看和修改。
  - 检测棒内 SSH `root` 是否仍为常见默认弱口令或空密码，在实验室页给出安全提示。

---

## P1：架构提速与真正的「零 Mac 配置」全自动网络体验

### 4. `MySticks.app` 优先走 `stickd` HTTP API（毫秒级轮询 + USB NCM 双通道容灾）
- **现状问题**：`stickd v0.4.0` 已在棒内运行，但 `StickStore` 每 2.5 秒轮询和控制操作仍在频繁起 `adb shell` bash 脚本，开销高且强依赖 `adb` 守护进程。
- **实现要求**：
  - 实现 `StickHTTPClient`：当 `stickd` 已同步在线时，优先通过 **USB NCM 直连 `http://192.168.68.1:17917`** 或 **`adb forward` `http://127.0.0.1:17917`** 调用 `/api/v1/status` 与各控制端点；仅在 `stickd` 未安装、待升级或 HTTP 超时时自动回退到 `ADBStickBridge` shell 通道。
  - 监听 macOS `NSWorkspace.didWakeNotification`（盒盖休眠唤醒），唤醒后 1 秒自动重探 USB/ADB 并恢复转发连接。

### 5. Mac Wi-Fi 断网 / 恢复自动联动切换棒内 DHCP 模式（依然零修改 Mac 系统设置）
- **实现要求**：
  - 在 `MySticks.app` 中新增「**随 Mac Wi-Fi 自动切换 4G 接管**」开关（使用 `Network` 框架 `NWPathMonitor` 监测 `en1` Wi-Fi 是否有可用外网）：
    - Mac Wi-Fi 在线 → 自动把棒内分流置为 `split`（仅回家网段走 4G，绝不抢 Mac Wi-Fi）；
    - Mac Wi-Fi 断开 → 自动把棒内分流切为 `full`（下发 `0.0.0.0/0` 默认网关，外网 + 回家无缝全走 4G）；
    - Mac Wi-Fi 恢复 → 自动切回 `split`。

### 6. 回家隧道闭环：WireGuard 一键导入 + TCP MSS Clamping + 回家内网 DNS
- **现状盲区**：
  - 4G LTE `wwan0` MTU 通常为 1400~1430，叠加 WireGuard 后可用 MTU 仅 ~1340；若无 MSS Clamping，会出现「能 ping 通家里但打开网页/传大文件卡死」的 PMTU 黑洞。
  - `split` 模式下棒子不下发全局 DNS，访问家里内网域名（如 `*.lan`、`*.home.arpa`）会因走 Mac 公网 DNS 而解析失败。
- **实现要求**：
  - `stickd` 在转发链自动维护 `iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu`（幂等检查，避免重复插入）。
  - 在 `MySticks` 支持导入/管理棒内 WireGuard 配置（`/opt/mysticks/wg/home.conf`，若系统未装 `wireguard-tools` 则给出清晰安装指引或离线包安装入口）及开关隧道。
  - 支持配置「回家域名后缀 -> 家里内网 DNS」条件转发规则写入棒内 `dnsmasq`。

---

## P2：长期无人值守可靠性与通信体验闭环

### 7. 短信本地持久化防满溢 + macOS 系统通知 + 远程 Webhook 转发
- **现状盲区**：SIM 卡与基带短信槽通常仅能存 20~50 条，存满后新验证码短信会被直接拒收！
- **实现要求**：
  - `stickd` 后台轮询到新短信后，自动持久化追加至 `/opt/mysticks/data/sms.json`（保留最近 500 条），并在确认落盘后可选清理 ModemManager/SIM 旧槽位防满溢。
  - `MySticks.app` 发现新入站短信时推送原生 `UNUserNotificationCenter` 通知（若识别出验证码，在通知操作按钮直接提供「复制验证码」）。
  - `stickd` 支持可选配置 Webhook（Bark / Telegram / 通用 HTTP POST），当棒子插在充电宝或家里 Homelab 时也能把收到的验证码实时推到手机。

### 8. 4G 假死自愈看门狗（Zombie Bearer Watchdog）与流量统计持久化
- **实现要求**：
  - 当 SIM 卡存在且处于已注册/应拨号状态时，`stickd` 低频检查 `wwan0` IP 与实际上游连通性；若发现假死（有 IP 但连续多次探测无响应），按阶梯策略自动恢复（重连 `nmcli con up modem` → `mmcli --simple-disconnect/connect` → 限频重启 `ModemManager`，带退避防止无卡/欠费时死循环折腾基带）。
  - 按 SIM（脱敏 Hash 标识，不存明文 IMSI）在 `/opt/mysticks/data/traffic.json` 低频（每 5 分钟或关机前）落盘累计月度上下行流量，重启不丢统计，且支持流量预警阈值。

### 9. 可选进阶：消费级可写 eUICC（9eSIM / ESTKme）`lpac` 集成预留
- 当外置卡槽插入实体 eUICC 卡时，利用两只棒子已实测具备的 `QMI UIM 1.36` 逻辑通道能力，在 `stickd` 中检测 `/opt/mysticks/bin/lpac`（`LPAC_APDU=qmi`）：支持读取 EID、列出已安装运营商 Profile、一键启用/禁用切换，以及粘贴 `LPA:1$...` 激活码下载写卡。
