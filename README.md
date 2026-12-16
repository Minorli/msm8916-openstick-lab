<p align="center">
  <img src="MySticks/Resources/AppIcon-1024.png" width="112" height="112" alt="MySticks App Icon" />
</p>

# MSM8916 OpenStick Lab

> **2026-12-16 · [v1.3.2 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2)（Debian 13 + Linux 6.12.1 双棒实机验收 & 一站式发版）**：已在 `1917` 主力棒与 `1679` 实验棒全部完成 **Debian 13.8 (Trixie) + `linux-postmarketos-qcom-msm8916 6.12.1` + 补丁版 DTB** 升级与优化（开机提速近半、解锁 6 路温度传感器与 `iptables raw`、修复 NM 1.52 + `wcn36xx` 热点 PMF 坑、修复 Mac Clash TUN 共存误报并支持带 TUN 断 Wi-Fi 自动接管）。`v1.3.2` Release 已一站式打包 DMG、6.12.1 内核、补丁版 DTB、开源工具集与 9008 基础底包，详见 [全流程刷机与升级手册](docs/FLASH_AND_UPGRADE_GUIDE.md)。
>
> **2026-12-15 · v1.3.1** 已完成 1917 实机原子升级与只读验收（`systemd` 加固、`preflight` 13+4 合并清单、空闲内存 12.4 MB），并修复短信校验 400、热点扫描保护、对时容错、菜单栏设置激活与自动安装至 `/Applications`。界面按任务重组为概览、通信、网络、出行、设备，网页改为底部 4 标签，见 [1.3 发布说明](docs/RELEASE_1.3.md)。
>
> v1.2.0：USB 入口鉴权、全量短信归档、按需采样、出发前自检和通用主备切换，见 [1.0.2–1.2 发布说明](docs/RELEASE_1.2.md)。
>
> v1.0.1 已通过 MySticks 自动升级 1917。[审查修复与实机验收](docs/RELEASE_1.0.1.md)涵盖设备配对、热点网段、网络试用和六项问题。1679 保留历史实测记录。[1.0 发布与验收](docs/RELEASE_1.0.md) · [出行助手与归档使用说明](docs/ITERATION_0.8.md)

面向两只已刷 OpenStick（Debian 12 arm64）的高通骁龙 410 随身 4G Wi-Fi 棒（实物标签 **1917** / **1679**）的硬件实验记录与全栈控制方案。

目标：**「棒子完全自治，Mac 零系统配置」**——插上任意一台 Mac 免驱上网、智能分流回家、管理短信与通话；拔下来插充电宝自动变身随身 Wi-Fi + 手机 Web 控制台；回家接入 Homelab 做备用 WAN 与带外管理。

---

## 界面预览

<table>
  <tr>
    <td align="center" width="70%">
      <img src="MySticks/Resources/screenshot-main.png" alt="MySticks 独立主窗口 · 概览" />
      <br />
      <sub><b>独立主窗口 · 概览</b>：5 分区侧栏、双棒切换、自检结论、测速与实时速率曲线、14 天流量柱状图与快捷控制</sub>
    </td>
    <td align="center" width="30%">
      <img src="MySticks/Resources/screenshot-menubar.png" alt="MySticks 菜单栏下拉控制中心" />
      <br />
      <sub><b>菜单栏下拉控制中心</b>：链路路径速览、一键切棒、隧道出口 / 热点 / 蜂窝数据 / 飞行模式</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="70%">
      <img src="MySticks/Resources/screenshot-travel.png" alt="MySticks 出行自检与合并清单" />
      <br />
      <sub><b>出行 · 出发前自检</b>：Mac 真实路由探测与棒端 13+4 项合并出发前清单</sub>
    </td>
    <td align="center" width="30%">
      <img src="MySticks/Resources/screenshot-web.png" alt="stickd 手机网页控制台" />
      <br />
      <sub><b>手机网页控制台（HTTPS :17943）</b>：充电宝场景底部 4 标签（状态 / 短信 / 网络 / 更多）</sub>
    </td>
  </tr>
</table>

---

## 核心组件与仓库结构

```text
msm8916-openstick-lab/
├── MySticks/          # 原生 macOS 控制中心（SwiftUI + AppKit + Swift Charts，独立窗口 + 菜单栏）
├── stickd/            # 棒内极轻量 Go 常驻 Agent（linux/arm64 静态单二进制，实测常驻 ~5 MB RAM）
├── tools/openstick-os/# OpenStick 分区备份、USB 反向代理、系统优化加固、6.12 DTB 补丁与 boot.img 打包脚本
├── docs/              # 从原厂 Android 到 Debian 13 + 6.12.1 + MySticks 全流程刷机指南与历代发布说明
├── identify.sh        # 兼容旧版 adbd 的单机硬件 / 基带 / USB Gadget 只读采集脚本
├── macos.md           # Mac 接入、大疆一代 4G 模块方案对比、短信与双向通话调研指南
└── README.md          # 仓库总览、两只实机盘点、出差与 Homelab 实验手册
```

```text
Mac (MySticks.app · 零系统配置)
  ├── USB CDC NCM / ADB Forward ──▶ stickd v1.3.1 (:17917)
  │     ├── ModemManager / QMI (LTE · SMS归档 · Webhook · Voice · lpac eUICC)
  │     ├── NetworkManager / dnsmasq (Option 121 回家分流 · Split-DNS · AP/STA)
  │     ├── Linux configfs (免插拔软切 CDC NCM / ECM / RNDIS + ADB)
  │     ├── GPIO SIM MUX (外置实体卡槽 ⇄ 板载贴片卡)
  │     ├── 内建 SOCKS5 代理 (:10808) + WireGuard + TCP MSS 防黑洞
  │     └── 充电宝自适应热点看门狗 + 内嵌 Web 控制台 (PIN 保护)
  └── 换插充电宝 ──▶ 手机连热点访问默认地址 https://10.42.0.1:17943/ 或 ssh root@10.42.0.1
```

### 快速开始

1. **构建并运行原生 macOS 客户端（自动编译、测试并嵌入 `linux/arm64` 版 `stickd`）**：

```sh
cd MySticks
sh Scripts/build-app.sh release
open /Applications/MySticks.app
```

2. **插入棒子即可自动接管**：`MySticks.app` 通过 eMMC 唯一序列号区分多只棒子，自动执行三校验握手（`bundle_sha256` + 磁盘二进制哈希 + 内存 `/healthz` 自算哈希），静默原子推送升级 `stickd`（失败自动回滚）、自动校准无电池 RTC 时钟，并可一键将基带校准分区在线备份至本机 `Application Support`。

> 详细文档：[从原厂 Android 到 Debian 13 + 6.12.1 与 MySticks 全接管指南](docs/FLASH_AND_UPGRADE_GUIDE.md) · [系统刷机/升级脚本](tools/openstick-os/README.md) · [MySticks 客户端文档](MySticks/README.md) · [stickd 棒内 Agent 与 API 文档](stickd/README.md) · [Mac 接入与双向语音调研](macos.md)

---

## 2026-12-14 实机盘点与验收记录

历史记录中，两只棒子均曾自动升级至 **`stickd v0.5.0`**，完成无电池 RTC 自动对时、eMMC 闪存延寿（`journald Storage=volatile`）、热点 Web PIN 保护、TCP MSS 防黑洞以及本机基带校准分区（`fsg / fsc / modemst1 / modemst2`）在线备份。

| 项目 | 1917 | 1679 |
| --- | --- | --- |
| SoC / CPU | MSM8916，4 核，最高 1 GHz | MSM8916，4 核，最高 1 GHz |
| RAM / eMMC | 512 MiB / V10008，7.05 GiB（根分区 6.7 GiB） | 512 MiB / V10008，7.05 GiB（根分区 6.7 GiB） |
| 系统 / 内核 | Debian 12 arm64，`Linux 6.4.0-rc4` | Debian 12 arm64，`Linux 6.4.0-rc4` |
| 主机名 | `wifi-1917` | `4G-wifi` |
| USB 模式 | 默认 RNDIS+ADB；已实测免插拔软切 `CDC NCM + ADB`（macOS 原生 `en2`，RTT 1.47 ms） | 默认 RNDIS+ADB（同内核支持 NCM/ECM） |
| 无线 | 2.4 GHz AP / STA 双模（wcn36xx），`hci0` 可见 | 2.4 GHz AP / STA 双模（wcn36xx），`hci0` 可见 |
| 基带版本 | `UFI103_CT 20220801` | `UFI103_CT 20220801` |
| 短信 / 通话接口 | QMI WMS 1.10、VOICE 2.1，ALSA 无声卡（二期拟走 `q6voice`） | QMI WMS 1.10、VOICE 2.1，ALSA 无声卡 |
| SIM / eSIM | 外置实体卡槽 + 板载中国电信 MFF2 贴片卡（GPIO `sim:en=0, sim:sel2=1` 可软切；非可写 eUICC；基带 QMI UIM 1.36 支持外置 eUICC + `lpac`） | 同左（12 组 GPIO 组合全测，1 外置槽 + 1 板载电信 MFF2） |
| `stickd` 状态 | v1.3.1 实机在线，已完成 `systemd` 加固、`preflight` 13 项、归档与分流验收 | v0.5.0 历史记录，待接入复测 |
| PCB 丝印与版本 | 待核对 | 待核对 |

两只的 `soc_id` 都是 206，revision 1.0，CPU part 为 `0xd03`。设备树的内存区为 512 MiB，内核报告 `MemTotal: 381596 kB`。eMMC 精确容量为 7,566,524,416 字节，根分区约 6.7 GiB，可用约 5.5 GiB。

两只的内核版本都是 `6.4.0-rc4-jsbsbxjxh66-compile+`。设备树的 `compatible` 为 `jsbsbxjxh66,ufix0x` 和 `qcom,msm8916`，`model` 把 UFI-001C、001B、003、103X、W001 列在一起。Mac 默认看到 `HandsomeMod Device`（`18d1:d001`），ADB 序列号均为固定 `0123456789`（`MySticks` 已改为通过每块板唯一的 eMMC 序列号区分多棒）。

**1917 的固件线索。** 机内 `/usr/local/sbin/` 的 `ufi103s-modem-test`、`ufi103s-modemmanager`、`ufi103s-usb-ssh-init` 逐文件 SHA-256 与 [ufi103s-debian 的三个脚本](https://github.com/maomomo-eth/ufi103s-debian/tree/5c65495b33ddad41328d9135d98b3f0b4541654e/assets/usb-ssh) 一致。该项目记录的 V02/V03 样机 eMMC 为 3,909,091,328 字节。本机可以参考其管理脚本和短信记录，选镜像还需要核对 PCB 丝印、原机分区表和设备树。[上游板型与容量](https://github.com/maomomo-eth/ufi103s-debian#2-硬件兼容性与限制)

**网络与 SIM 实测结论。** 两只板载的中国电信 MFF2 贴片卡均可被 GPIO 软切并由 `ModemManager` 识别，但目前均被运营商拒网/停留在搜网（`registration-denied` / `searching`，大概率未在厂商公众号激活或已停机）；后续 4G 联网、短信收发与 VoLTE 实测优先使用外置实体卡槽插入正规手机卡或消费级可写 eUICC 卡（9eSIM / ESTKme）。

---

## 在 Mac 上终端复测

在终端安装或解压 [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools)，确保 `adb` 在 PATH 内。一次接一只，等 Debian 和 ModemManager 启动后执行对应命令：

```sh
adb devices -l
sh identify.sh 1917

# 换接 1679 后
sh identify.sh 1679
```

脚本兼容本机旧版 `adbd`（自动处理 PTY 与截断检测），查询硬件、USB 功能、网络、基带、短信与语音接口，以 `Probe complete` 收尾表示采集完整。

---

## 出差场景

| 用法 | 前置条件 | 验收 |
| --- | --- | --- |
| USB 直连电脑 + 智能回家分流 | 切换 `CDC NCM + ADB`，棒内配置 Option 121（`split` / `full`） | 有 Wi-Fi 时仅回家网段走 4G；断 Wi-Fi 时自动切全量 4G（`NWPathMonitor` 联动，零改 Mac 配置） |
| 充电宝独立热点 | `stickd` `powerbank.watchdog` 自动感知非 USB 主机供电 | 开机确认独立供电后自动拉起 Wi-Fi 热点，手机连上后可访问默认地址 `https://10.42.0.1:17943/`（自签名证书，PIN 解锁） |
| 随身路由器的 USB WAN | 路由器支持棒子当前的 USB 网络模式（NCM / ECM / RNDIS） | 路由器获得上游地址，Wi-Fi 客户端可用，拔插可重连 |
| 出差访问家中服务 | 棒内运行 WireGuard 或 Tailscale（自动启用 TCP MSS Clamping） | 回家子网与内网域名（Split-DNS）访问流畅，大文件/HTTPS 无 PMTU 卡死 |

---

## Homelab 场景

| 玩法 | 分工 | 验收 |
| --- | --- | --- |
| 备用 WAN | 棒子提供 LTE（配合 `stickd` 4G 假死自愈看门狗），OpenWrt 或 Linux 网关负责切换和回切 | 模拟上游断网及网线拔出，记录检测、恢复和回切耗时；限制备线大流量 |
| 带外管理 / IP-KVM 联用 | LTE 棒为独立管理主机或 NanoKVM / PiKVM 提供 4G 独立链路 | 家里宽带与主路由停机时仍可通过 4G 隧道访问管理面或 BIOS |
| 蜂窝质量监测 | 棒端采集指标，常开主机承接 Prometheus / Grafana 或 Home Assistant MQTT | 监控注册状态、重连次数、RSRP/RSRQ/SINR 与应用层连通性 |
| 短信验证码网关 | `stickd` 本地持久化短信 + 自动清理 SIM 防满溢 + Bark/Webhook 远程推送 | 副卡插在家里 24×7 收验证码直推手机，短信内容留在自有通道 |
| 轻量 Linux 节点 | 开启 `flash-guard`（`journald Storage=volatile`）保护廉价 eMMC | 核对剩余 RAM/eMMC，测断电和重启恢复 |

---

## 上游和可探索的项目

OpenStick-Builder 的 README 列出几个板型的设备树选项，包括 `yiming-uz801v3`、`thwc-ufi001c`、`thwc-uf896`、`jz01-45-v33` 和 `fy-mf800`。实物板号确认前，优先沿用各自已经启动成功的内核与设备树。

| 项目或资料 | 可以验证或借鉴什么 |
| --- | --- |
| [OpenStick 上游](https://github.com/OpenStick/OpenStick) · [OpenStick-Builder](https://github.com/kinsamanka/OpenStick-Builder) | 查 MSM8916 移植历史与构建流程（Debian / Alpine） |
| [HandsomeMod](https://github.com/HandsomeMod/HandsomeMod) · [msm8916-openwrt](https://github.com/hkfuertes/msm8916-openwrt) | OpenWrt 衍生方案、自带路由与 LuCI |
| [DJOneHubNative](https://github.com/cr-zhichen/DJOneHubNative) · [dji-4g-manager](https://github.com/zhengchangr/dji-4g-manager) · [dontmove-kit](https://github.com/SheldonJoO/dontmove-kit) | 大疆一代 4G 模块的原生 SwiftUI + Go 架构、SOCKS5 分流与异地 SIP 语音网关参考 |
| [OpenStick-Dashboard](https://github.com/ptrinh/OpenStick-Dashboard) · [dongie-rs](https://github.com/derpyspike/dongie-rs) · [SimAdmin](https://github.com/3899/SimAdmin) · [kstick-router](https://github.com/caseypaite/kstick-router) | MSM8916 仪表盘、Tailscale 管理、信号历史、看门狗与短信网关 |
| [AirSimHub](https://github.com/Viper-Boss/AirSimHub) · [dongie-ims](https://github.com/derpyspike/dongie-ims) · [msm8916-openwrt VoLTE 指南](https://github.com/akbar-npj/msm8916-openwrt/blob/main/Docs/Modem%20Stability/221_VOLTE_GUIDE.md) | 双向语音两条实测路线（内核 `q6voice` PCM vs 用户态 IMS + WebRTC） |
| [UFI103S Debian 实机记录](https://github.com/maomomo-eth/ufi103s-debian) · [openstick-trixie](https://github.com/brucekomike/openstick-trixie/blob/main/config/alpine-gadget/setup_gadget.sh) | 同源脚本参考与 NCM + ACM + ADB `configfs` 组合 |
| [estkme-group/lpac](https://github.com/estkme-group/lpac) · [ModemManager](https://modemmanager.org/) · [libqmi](https://gitlab.freedesktop.org/mobile-broadband/libqmi) | QMI UIM 1.36 逻辑通道读写消费级 eUICC（9eSIM/ESTKme）与蜂窝控制 |
| [postmarketOS 设备索引](https://wiki.postmarketos.org/wiki/Devices) · [msm8916-mainline](https://github.com/msm8916-mainline/linux) · [Linux USB gadget configfs](https://docs.kernel.org/usb/gadget_configfs.html) | 主线内核驱动、设备树与复合 USB Gadget 文档 |
| [Tailscale](https://tailscale.com/kb/1019/subnets) · [WireGuard](https://www.wireguard.com/quickstart/) · [OpenWrt mwan3](https://openwrt.org/docs/guide-user/network/wan/multiwan/mwan3) | 回家隧道、Exit Node 与双 WAN 健康切换 |

---

## 隐私与安全约定

公开记录统一使用 `1917` 和 `1679` 两个标签。完整 USB/eMMC 序列号、IMEI、ICCID、IMSI、电话号码、真实 Wi-Fi 密码/周边 SSID、ADB/SSH/VPN 密钥、原始基带分区镜像（`fsg / fsc / modemst1 / modemst2` 仅保存在本机 `~/Library/Application Support/MySticks/Backups/`）及含敏感信息的日志均严格留在本地，不进入 Git 仓库。
