# MySticks & stickd 项目技术审查报告

> 本文保留原始审查基线。最新进展见 [1.0.1 逐项复核与实机验收](RELEASE_1.0.1.md)。

- **仓库**：`msm8916-openstick-lab`（分支 `main`，最新提交 `738ccb1`）
- **目标硬件**：高通 MSM8916 OpenStick（实测板型 `UFI103_CT`，512 MB RAM / 7 GB eMMC，Debian 12 arm64，内核 `6.4.0-rc4-jsbsbxjxh66-compile+`）
- **代码规模**：总计约 **12,749 行**（Go 后端 `stickd` + 嵌入式 Web UI + macOS 原生 SwiftUI 客户端 `MySticks.app`）
- **隐私说明**：本文档已做完整脱敏，不含任何真实密钥、域名、公网 IP、手机号、IMEI / ICCID / IMSI 或真实短信内容。

---

## 一、项目定位与总体架构

本项目将两只低成本高通 MSM8916 4G 随身 Wi-Fi 棒（标识 `1917` 主力 / `1679` 备用）改造为一套面向 macOS / iPadOS / 充电宝独立出行的便携蜂窝网络与回家网关系统，由三部分组成：

```mermaid
flowchart LR
    subgraph Host["宿主机 (Mac / iPad / 手机)"]
        App["MySticks.app (SwiftUI)"]
        Safari["Safari / 移动端浏览器"]
        HostNet["USB 网卡 (CDC NCM) / Wi-Fi"]
    end

    subgraph Stick["OpenStick (MSM8916 Debian arm64)"]
        ADB["adbd (FunctionFS)"]
        USB0["usb0 (10.191.17.1/24)"]
        WLAN0["wlan0 (10.42.0.1/24 AP / STA)"]
        Stickd["stickd (Go HTTP API + 守护 + Web UI)"]
        MM["ModemManager / qmi-proxy / NetworkManager"]
        WG["WireGuard (home 隧道)"]
        WWAN["wwan0 (4G LTE)"]
    end

    Home["家庭 OpenWrt 网关 (172.16.0.0/24)"]

    App -->|"ADB forward (127.0.0.1:17917/17918)"| ADB --> Stickd
    App -.->|"USB 直连兜底"| USB0 --> Stickd
    Safari -->|"USB 免 PIN / 热点需 PIN"| Stickd
    HostNet <-->|"DHCP Option 121 分流"| USB0
    HostNet <-->|"2.4GHz 热点"| WLAN0
    Stickd --> MM --> WWAN
    Stickd --> WG -->|"UDP 51820"| Home
```

### 核心模块与代码分布

| 层级 | 主要文件 | 行数 | 职责 |
|---|---|---:|---|
| **设备端 Go Agent (`stickd`)** | `stickd/cmd/stickd/main.go`、`internal/agent/{collector,controller,server,system,sms_store,watchdog,auth,speedtest,euicc,types}.go`、`internal/socks5/socks5.go` | ~4,600 | 状态采集（QMI/MM/NM）、系统控制、本地 HTTP API、看门狗自愈、SOCKS5、测速、持久化归档 |
| **嵌入式移动端 Web** | `stickd/internal/agent/web/index.html` | 356 | 经 `go:embed` 打进单文件二进制，供手机（热点）与 iPad（USB）零 App 直接操控 |
| **macOS 客户端 (`MySticks.app`)** | `MySticks/Sources/MySticks/{App,Models,Services,Views}/*` | ~7,400 | 原生 SwiftUI 窗口与菜单栏控制中心、ADB/HTTP 双通道管理、自动部署 `stickd`、通知与持久化日志 |
| **自动化测试** | `stickd/internal/agent/collector_test.go`、`internal/socks5/socks5_test.go` | 431 | `nmcli` 解析、Option 121、WireGuard 脱敏与改写、QMI/MM JSON 解析、ACL 与 PIN 鉴权、SOCKS5 |

---

## 二、完整开发过程与关键排障记录

项目经历了从硬件接管、多棒冲突治理、WireGuard 路由落地、数据采集纠偏，到外地酒店实地长测的完整迭代周期（关键提交节选）：

### 阶段 1：硬件接管、双棒去冲突与 macOS 免驱上网
1. **双棒 USB 序列号与 MAC 碰撞**：两只 OpenStick 出厂均硬编码 `0123456789` 序列号和相同 USB MAC，同时插入时 ADB 和 macOS `IONetworkStack` 互相踩踏。
   - **解决**：为两只棒持久化独立 USB Gadget 序列号（`openstick-1917` / `openstick-1679`）与独立 MAC（`02:19:17:00:19:17/18`、`02:19:17:00:16:79/7a`），为每只棒分配独立 ADB 转发端口（`17917` / `17918`），并在 HTTP 层校验 `decoded.label == stickID` 防止串台。
2. **macOS 免驱 CDC NCM 与 `os_desc` 坑**：原厂 RNDIS 在 macOS 无原生驱动；切到 `CDC NCM` 时若保留 `os_desc/use=1` 会导致 macOS `IOInterfaceState` 卡在 `0`（`inactive`）。
   - **解决**：在 `linux-usb-gadget` 与 `SwitchUSBProtocol` 中为 NCM/ECM 关闭 `os_desc/use=0`，实现冷启动直进 `CDC NCM + ADB` 且失败自动回退 RNDIS。
3. **编译工具链兼容（macOS 27 CommandLineTools）**：`MacOSX27.2.sdk` 缺少 `SwiftUIMacros`，导致 `swift build` 报错。
   - **解决**：在 `MySticks/Scripts/build-app.sh` 中增加 SDK 自动探测，检测到缺失时自动回退至 `MacOSX26.sdk`。

### 阶段 2：WireGuard 回家与三态出口（`10d6e00`）
1. **内核缺少 `iptable_raw` 导致全局模式失败**：`wg-quick` 默认处理 `AllowedIPs = 0.0.0.0/0` 时会调用 `iptables -t raw` 做 rp_filter，而 MSM8916 原厂内核未编入 `iptable_raw`。
   - **解决**：在 `stickd/internal/agent/system.go`（`RewriteWireGuardAllowedIPs`）改为 `Table = off` + `fwmark 51820` + `suppress_prefixlength 0` 策略路由，并在全局模式下自动下发 `dnsmasq` 上游至家里网关防 DNS 污染；同时支持配置脱敏展示与 `<KEEP_EXISTING_PRIVATE_KEY>` 占位保留私钥。
2. **无 Wi-Fi 断网防呆**：Mac 断开 Wi-Fi 时禁止选择「仅内网分流（`split`）」，避免下发无默认网关导致整机断网。
3. **短信与通话真实化**：从截断的 `-K` 解析改为 `mmcli --sms=<id> -J` / `-o <id> -J` 结构化 JSON 解析，支持多行中文短信、真实时间戳、归档合并与发送/删除，以及真实来电轮询、接听/挂断/DTMF。

### 阶段 3：真实基带遥测与高阶控制（`71ecff2`）
1. **MSM8916 `wwan0` sysfs 流量永远为 0**：`bam_dmux` 驱动不更新 `/sys/class/net/wwan0/statistics/*`。
   - **解决**：改为调用 `qmicli -p --wds-get-packet-statistics` 读取基带硬件字节计数，并增加 30 天按日持久化、`SIGTERM` 退出落盘和首次采样基线对齐。
2. **真实射频与身份采集**：接入 `mmcli --signal-setup=5` + `qmicli --nas-get-cell-location-info`，拿到真实 `Band / EARFCN / RSRP / RSRQ / SINR / PCI / Cell ID / TAC` 以及 `IMEI / 本机号码 / ICCID / IMSI`（UI 默认脱敏）。
3. **硬件维护能力**：加入 LTE 频段锁、4G 制式锁、夜间熄灯、基带软重置、安全重启。

### 阶段 4：出行场景、测速、LED 纠偏与界面去 AI 味（`755693c`）
1. **三颗 LED 恢复原厂闪烁**：早期恢复 LED 时误写了 `default-on` 导致三灯常亮；读取设备树后改为动态还原原厂触发器——绿灯 `heartbeat`（心跳）、红灯 `mmc0`（闪存读写）、蓝灯 `phy0tx`（Wi-Fi 发包），并修正 `ReadLEDsMuted` 改为检查 `[none]`。
2. **国内 / 国际轻流量测速**：新增 `speedtest.go`（约 2 MB/次），可直观对比 4G 直出与 WireGuard 全局出口延迟和速率。
3. **全球出行 / 充电宝 / iPad 适配**：加入蜂窝数据独立开关、数据漫游（`gsm.home-only`）、注册状态/PLMN 展示、APN 一键自动、Wi-Fi 1–11 全球通用信道、国内外双节点 SNTP 与看门狗；iPad 接入 USB 打开 Web 控制台免输 PIN 且可一键切 USB 路由模式。
4. **重构 `SetWorkMode` 避开 USB 重枚举死锁**：实测发现用 ConfigFS 切 `仅 ADB 调试` 会导致 MSM8916 枚举卡死、ADB 失联；改为 `nmcli con down usb && ip link set usb0 down` 实现毫秒级无损切换 `仅 USB / 仅热点 / USB + 热点`，ADB 全程不断连。
5. **界面与文案重构**：全量清理编号圆圈、长段解释和模板化词藻，按原生 macOS 工具的克制风格重组信息层级，并将演示模式、USB 协议、SOCKS5、系统诊断与日志归入菜单或折叠区。

### 阶段 5：外地酒店实地长测与深度排障（`e179ea8` → `738ccb1`）
1. **冷启动 `sim-missing` 根因彻底定位（`e179ea8`、`b8c6195`）**：
   - 在外地酒店冷启动插棒时复现了 `sim-missing`。通过新增的 `/api/v1/logs` 抓到真实根因：`rmtfs` 启动耗时长达 ~33 秒，基带就绪后 `QMI DMS` 停在 `shutting-down`，更深层的是即便 `QMI UIM` 已报 `Card state: 'present'`，**`QMI DMS UIM` 仍卡在 `not-present / UimUninitialized`**，导致 `ModemManager` 连续 6 次查 PIN 状态超时失败。
   - **解决**：在 `watchdog.go` 与开机脚本 `wg-home-autostart.sh` 中补齐完整自愈链：`--dms-set-operating-mode=online` → **`--uim-sim-power-off=1` → `--uim-sim-power-on=1`**（清掉 `UimUninitialized`）→ 重启 `ModemManager` → 拉起 `modem` 与 `WireGuard`。
2. **自定义 USB 网段无遗漏迁移（`38dd493`）**：将所有写死 `192.168.68.1` 的位置（Option 121 网关、本地访问白名单、App 直连探测与 ADB 兜底）全部改为动态识别，并将 `1917` 实机迁移至 `10.191.17.1/24`，彻底避免与常规路由器或其他棒子冲突。
3. **短信已读持久化与 CSFB 掉线自愈（`984b7f2`、`738ccb1`）**：
   - 将短信已读记录持久化至 `UserDefaults` 并修复单会话进入未标已读问题。
   - 外地实测来电触发 CSFB 回落失败（当地联通 2G/3G 退网）时，4G 承载会被短时打断且 NetworkManager 耗尽重试次数不再重拨；在看门狗中补上非手动关闭时的 `registered -> nmcli con up modem` 自动重拨。
4. **双端持久化日志**：Mac 端新增 `AppLogger.swift`（`~/Library/Logs/MySticks/mysticks.log`，2 MB 轮转 + OSLog）；棒端新增 POST 请求审计日志与 `/api/v1/logs` 聚合查看。

---

## 三、已实现功能列表（均已在 `1917` 实机验证）

### 1. 网络、路由与隧道
- **三种工作方式无损切换**：`仅 USB` / `仅热点` / `USB + 热点`（不重启 USB Gadget，ADB 不断连，实测 Mac `en7` 同步 `active/inactive`）。
- **DHCP Option 121 棒侧分流**：支持「仅内网分流（`split`）」与「全部流量（`full`）」，配置保存在棒内，换任何 Mac 零配置即插即用；支持自定义内网网段 CIDR 与内网 Split-DNS；内置 `iptables` TCP MSS Clamping 防 PMTU 黑洞。
  - *酒店实测*：Mac 默认流量走酒店 Wi-Fi（`en0`），同时直连家里 `172.16.0.1` 仅 `58.9 ms` 零丢包。
- **Mac Wi-Fi 断网自动故障转移**：通过 `NWPathMonitor` 监测 Mac Wi-Fi 状态，可选断网自动切 `full`、连回自动恢复 `split`；无 Wi-Fi 时前端强制禁用 `split`。
- **WireGuard 三态出口**：`关闭（直出 4G）` / `仅内网（回家）` / `全局出口（全流量经家中网关 + 家里 DNS）`；配置编辑器支持脱敏回显与私钥占位保留；冷启动自动拉起。
  - *酒店实测*：跨城 `global` 模式下 `https://www.google.com` 返回 `HTTP/2 200`。
- **自定义 USB 网段支持**：动态识别 `usb0` 网关与子网，`1917` 已稳定运行在 `10.191.17.1/24`（Mac `en7` 获取 `10.191.17.233`）。
- **板载 Wi-Fi 双角色**：支持 2.4 GHz 热点 AP（SSID/密码/信道 1–11、在线客户端列表）与 STA 客户端扫描联网。
- **国内 / 国际轻流量测速**：棒内直测延迟与下载速率（约 2 MB/次），支持 App 与移动端 Web 调用。
  - *酒店实测*：国内阿里云 `67 ms · 25.6 Mbps`；国际直出 `199 ms · 13.5 Mbps`；国际全局出口 `296 ms · 10.6 Mbps`。
- **本地 SOCKS5 代理**：Go 内置 SOCKS5 服务器（`127.0.0.1:10808`），收纳于高级折叠区按需启停。

### 2. 蜂窝、SIM、短信与语音信令
- **蜂窝与漫游控制**：独立蜂窝数据开关（关数据不断短信/信令）、数据漫游开关（`gsm.home-only`）、飞行模式、外置卡槽/板载贴片卡 GPIO 软切、APN 自动与运营商预设、网络制式与动态 LTE 频段锁。
- **真实硬件流量与 30 天历史**：通过 QMI WDS 硬件计数统计今日 / 本月 / 本次开机流量，按日落盘近 30 天记录，优雅关机/重启前自动刷盘；支持月配额设置与清零。
- **射频与设备身份遥测**：实时 `Band / EARFCN / RSRP / RSRQ / SINR / PCI / Cell ID / TAC / PLMN / 注册状态`；`IMEI / 本机号码 / ICCID / IMSI` 默认脱敏展示，支持明文切换与一键复制。
- **短信收发、归档与远程转发**：JSON 完整解析收发短信、本地持久化归档（上限 500 条）、自动提取验证码并支持系统通知与一键复制、已读状态持久化、删除同步清理基带槽位、可选 SIM 槽位自动防满溢与 Bark/JSON Webhook 远程推送。
- **通话信令控制**：实时轮询呼叫列表、来电通知、拨号/接听/挂断/DTMF/清理记录（受硬件限制不含语音音频，详见第四节）。

### 3. 硬件守护、出行自治与安全
- **多重后台看门狗**：
  - 开机基带自愈（检测并修复 `DMS shutting-down` 与 `DMS UIM UimUninitialized`）；
  - 蜂窝承载掉线自愈（`registered` 自动重拨 + 国内外双节点 `223.5.5.5` / `1.1.1.1` 僵死探测与指数退避恢复）；
  - 充电宝独立模式看门狗（无 USB 主机 15 秒后自动拉起 Wi-Fi 热点 + 纯 IP SNTP 对时）；
  - 无电池 RTC 时钟自动校准（Mac USB 自动同步 + 国内外 4 组纯 IP SNTP）。
- **物理 LED 夜间熄灯**：支持一键熄灭并准确恢复设备树原厂闪烁触发器（`heartbeat` / `mmc0` / `phy0tx`）。
- **安全与防变砖**：基带校准分区（`fsg/fsc/modemst1/modemst2`）冷备份至本机 `Application Support`（带 SHA-256 校验）；`journald` 内存日志防 eMMC 磨损；管理接口严格限制本地子网（蜂窝/外网 403），热点侧强制 6 位 PIN 鉴权，USB 直连免 PIN；SSH 弱口令提醒；`stickd` 三重 SHA-256 校验原子升级与失败回滚。
- **移动端嵌入式 Web 控制台**：单文件内置在 `stickd`，支持手机连热点（`10.42.0.1:17917`）与 iPad 插 USB（`10.191.17.1:17917`）完成全部核心操控。
- **持久化日志与只读诊断**：Mac 本机日志文件 + 棒内 `journalctl` 聚合接口 + 预设只读诊断终端。

---

## 四、未实现 / 受硬件限制的功能

以下功能经过实机核验，属于明确未实现或受当前硬件/固件物理限制无法实现项：

1. **VoLTE（高清语音）与双向通话声音（硬件/固件硬限制）**
   - 实查 `1917`（`UFI103_CT`）QMI 服务列表仅有 `wds/dms/nas/wms/voice/uim/pdc`，**基带固件出厂未包含 IMS/VoLTE 协议栈（无 `imsa/imss/imsp`）**。
   - 在国内 2G/3G 已退网地区，CSFB 语音回落会因无 2G/3G 语音基站而失败（表现为对方听到关机或忙音）。
   - 当前内核未开启 `CONFIG_SND_SOC_QCOM`，无 `q6voice`/ALSA 音频设备，无法把通话语音桥接到 Mac 扬声器与麦克风。
2. **原生 AT 命令交互终端（明确放弃）**
   - 实测 `/dev/wwan0at0` 与 `/dev/wwan0at1` 被 `ModemManager` 独占，直接读写会超时卡死；项目已全部改为经由 `qmi-proxy`（`qmicli -p`）和 `mmcli` 安全交互，不提供破坏稳定性的裸 AT 串口终端。
3. **eUICC / eSIM 实际写卡验证（接口就绪，未实卡测试）**
   - `stickd` 已实现 `lpac` 调用封装与前端界面，但设备内未预装 `lpac` 二进制，也未插入外置可写 eUICC 实体卡（如 9eSIM/ESTKme）做端到端写卡测试。板载第二张芯片为不可写普通电信 MFF2 物联网卡。
4. **5 GHz Wi-Fi 与 Wi-Fi 中继（AP+STA 并发）**
   - MSM8916（WCN3620）无线芯片仅支持 2.4 GHz，且稳定工作在单角色（AP 热点或 STA 客户端二选一），不支持同时开热点并桥接上级 Wi-Fi。
5. **App 内直接修改 USB 网段 / USB 序列号的图形化界面**
   - 后端与客户端已全面支持动态识别自定义 USB 网段与序列号，但修改 `usb.nmconnection` 地址和 `/usr/sbin/linux-usb-gadget` 目前仍需一次性通过 ADB/脚本配置，未做成 App 内的表单按钮。
6. **macOS 应用签名与公证 / 开机自启（Login Item）**
   - 目前 `build-app.sh` 输出的是本地未签名 Debug/Release `.app` 包，未接入 Apple Developer 证书公证，也未添加 `SMAppService` 登录自启开关。

---

## 五、已知缺陷、隐患与技术债（供代码审查重点关注）

以下是对当前实现最坦诚的自我审视，建议审查人重点评估：

### 架构与性能类
1. **双通道轮询冗余（ADB + HTTP 同时存在）**
   - `StickStore.pollOnce()` 每 2.5 秒仍先跑一次较重的 ADB Shell 复合脚本（`bridge.probeStick`），再异步调用 `stickd` 的 `/api/v1/status` 覆盖状态。当 `stickd` HTTP 已就绪时，完全可以降频或跳过 ADB 全量探测（只用 ADB 做设备插拔列表与端口转发保活），显著降低棒子 512 MB 内存 / CPU 占用和耗电发热。
2. **单次 `/api/v1/status` 串行子进程开销偏大**
   - `Collector.Collect()` 每次请求串行 fork 约 10–14 个外部命令（`uname/free/df/ip/nmcli/mmcli/qmicli/wg/iptables`），在 MSM8916（四核 A53 800 MHz）上耗时约 0.8–1.5 秒；若多个页面（App + Web UI）同时轮询，容易造成并发堆积。应引入短 TTL（如 1.5–2 秒）单飞缓存（`singleflight`）与慢变字段（OS/内核/IMEI/ICCID/支持频段）启动级缓存。
3. **`StickStore.swift` 过于庞大（1,607 行）**
   - 状态管理、轮询、SMS 合并、通话计时、硬件动作封装与演示数据全部堆在一个类里，后续维护成本高，建议按领域拆分为 `TelemetryPoller`、`SMSService`、`VoiceService`、`NetworkController`。
4. **控制动作路径不统一**
   - `StickStore` 中部分操作走 `StickHTTPClient`（如 WireGuard、测速、数据/漫游、工作方式），另一些仍直接走 `ADBStickBridge`（如热点配置修改、Wi-Fi 扫描、SIM 切换、USB 协议切换）。应统一收敛为「HTTP 优先 + ADB 仅做安装/恢复」。

### 边界条件与可靠性类
5. **部分状态仅存在 `stickd` 内存，重启服务后丢失**
   - `Controller.AirplaneMode` 与 `Controller.UserDisabledData` 仅保存在内存字段中。如果用户手动关闭了蜂窝数据，之后 `stickd` 升级重启，看门狗会因 `UserDisabledData` 重置为 `false` 而自动把蜂窝数据重新拉起。应持久化到 `/opt/mysticks/config.json`。
6. **`Option 121` 改写依赖 `usb0` 短暂重连，macOS 偶发 DHCP 刷新延迟**
   - 切换 `split/full` 或修改 USB 网段时，macOS DHCP 客户端有时需要 2–5 秒才丢弃旧租约；极端情况下若 `en7` 的网络服务顺序排在 `en0` 之前且曾处于 `full` 模式，macOS DNAv4 缓存可能导致短暂抢路由。
7. **`wg-home-autostart.sh` 属于设备侧手动部署脚本，尚未纳入 `stickd` 统一托管**
   - 目前开机拉起 WireGuard 的 `mysticks-wg-home.service` 仅部署在 `1917` 本机 `/opt/mysticks/bin/`，未打包进 `MySticks/Resources/agent/` 的安装器；如果换到第二只棒 `1679` 上，目前不会自动安装该开机自启单元。
8. **Swift 客户端缺少自动化单元测试**
   - `stickd` 有 12 组 Go 单元测试覆盖核心解析与鉴权逻辑，但 `MySticks` Swift 侧尚无 `XCTest`（如 SMS 合并去重、OTP 提取、状态机映射）。
9. **WireGuard 状态检测仅检查接口存在，未检查最近握手时间（`latest handshake`）**
   - 若远端公网 IP 变更（家庭 DDNS 刷新）或 NAT 映射过期，本地 `home` 接口依然 `UP`，但隧道实际已不通。当前未自动检测握手超时并重新解析 Endpoint（`wg set home peer ... endpoint`）。
10. **测试/开发期残留关注点**
    - `1917` 上此前为了实测开启了 `journald` 内存模式（`Storage=volatile`），重启后系统日志会清空，不利于排查隔夜异常重启。
    - `MySticks/Scripts/build-app.sh` 每次运行仍会覆盖 `Resources/agent/stickd-linux-arm64`（已被 `.gitignore` 或已跟踪需留意二进制体积）并可能触碰图标文件。

---

## 六、后续值得做的好功能建议（按性价比排序）

### P0：高收益稳定性增强（强烈建议优先做）
1. **WireGuard DDNS 变化与握手保活守护**：定期检查 `wg show home latest-handshakes`，若超过 3 分钟无握手则重新解析 Endpoint 域名并刷新 peer endpoint（解决家庭宽带 24–72 小时重拨换公网 IP 后隧道失联的问题）。
2. **把 `mysticks-wg-home.service` 与 USB 唯一化配置纳入一键初始化向导**：新插第二只棒 `1679` 时，App 一键完成序列号/MAC 去重、自定义 USB 网段（如 `10.167.9.1/24`）、CDC NCM 开机默认化与 WireGuard 开机自启安装。
3. **`stickd` 采集单飞缓存 + 降频 ADB 轮询**：将 `/api/v1/status` 平均响应从 ~1s 压到 ~10ms（缓存命中），同时大幅降低棒子待机温度与充电宝耗电。
4. **持久化用户开关偏好**（`UserDisabledData`、`AirplaneMode`、`LEDsMuted` 写入 `config.json`，冷启动自动按用户意图恢复）。

### P1：高频实用体验升级
5. **IPv6 支持与出口 IP / 地理位置查询**：当前只展示 IPv4，而实测运营商已下发原生 IPv6；测速卡片可顺手显示当前公网出口 IP 与归属地（直观验证当前走的是本地 4G 还是家里出口）。
6. **App 内图形化修改 USB 网段与热点客户端限速/踢人**：方便多棒用户直接在「网络」页设置每只棒子的专属网段，并可在出差共享热点时查看/管理接入设备。
7. **短信增强（关键词过滤转发 + 双向搜索 + 导出）**：Webhook 转发支持仅转发验证码/指定发件人，避免广告短信轰炸手机推送。
8. **温度传感器与供电电压/电流遥测**：读取 MSM8916 `/sys/class/thermal/thermal_zone*/temp` 展示芯片实时温度，高温时（如车内/充电宝闷热环境）主动提醒或自动降频/关热点。
9. **macOS 登录自动启动 + 菜单栏精简模式**：增加 `SMAppService` 开机自启与仅常驻菜单栏选项。

### P2：进阶玩法
10. **多棒自动负载均衡 / 故障切换**：同时插 `1917`（联通）与 `1679`（移动/电信）时，主棒 4G 失联自动将流量与回家隧道切到备棒。
11. **OTA 离线包校验与 Swift XCTest 套件**：为 `MySticks` 补齐状态机、短信合并与分流逻辑的单元测试，便于多人协作审查与持续演进。
