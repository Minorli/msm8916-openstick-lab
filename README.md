# MSM8916 OpenStick Lab

两只已刷 OpenStick 的骁龙 410 随身 Wi-Fi，实物标签为 **1917** 和 **1679**。目标是让 Mac 通过 USB 上网、管理短信和通话，出差时能随身用，回家后能接入 Homelab。

**2026-12-14 实测** · 两只均可从 Mac 通过 USB ADB 管理。默认 RNDIS 在这台 Mac 上不生成网卡；1917 已实测免插拔软切 `CDC NCM + ADB`，macOS 原生免驱识别为 USB 网卡（RTT ~1.5 ms）并可由棒内 DHCP Option 121 自动下发回家分流路由而不抢占 Mac Wi-Fi。1917 主板实测内置一颗中国电信 MFF2 物联网贴片 USIM（非可写 eUICC），可通过板载 GPIO 在外置卡槽与贴片卡间软切。LTE 拨号、短信收发和普通电话仍待插卡测试；1917 已能查询短信路由和呼叫状态，双向通话还缺可用的音频通路。

- [Mac 接入、短信与电话实验指南](macos.md)：大疆一代模块的 Mac 客户端、同类 MSM8916 项目、源码入口、实测差异和复测命令。
- [MySticks](MySticks/README.md) · [stickd](stickd/README.md)：原生 macOS 控制中心（独立窗口 + 菜单栏）与棒内 Go 常驻 Agent（支持 SHA-256 握手、原子升级与自动回滚）。

## 两只棒子的实测记录

| 项目 | 1917 | 1679 |
| --- | --- | --- |
| SoC / CPU | MSM8916，4 核，最高 1 GHz | MSM8916，4 核，最高 1 GHz |
| RAM / eMMC | 512 MiB / V10008，7.05 GiB | 512 MiB / V10008，7.05 GiB |
| 系统 | Debian 12 arm64，Linux 6.4.0-rc4 | Debian 12 arm64，Linux 6.4.0-rc4 |
| USB | RNDIS + ADB，ADB 可用 | RNDIS + ADB，ADB 可用 |
| 无线 | 2.4 GHz AP 已启动，hci0 可见 | 2.4 GHz AP 已启动，hci0 可见 |
| ModemManager | `failed / sim-missing`，上报 LTE B1/B3/B5 | `failed / sim-missing`，上报 LTE B1/B3/B5 |
| 基带版本 | `UFI103_CT 20220801` | `UFI103_CT 20220801` |
| 短信 / 通话 | QMI WMS 1.10、VOICE 2.1，当前仅紧急呼叫，ALSA 无声卡 | QMI WMS 1.10、VOICE 2.1，当前仅紧急呼叫，ALSA 无声卡 |
| SIM / eSIM | 外置卡槽 + 板载中国电信 MFF2 贴片卡（GPIO `sim:en=0, sim:sel2=1` 可软切；QMI UIM 1.36，板载非可写 eUICC） | 外置卡槽 + 板载中国电信 MFF2 贴片卡（GPIO `sim:en=0, sim:sel2=1` 可软切；QMI UIM 1.36，板载非可写 eUICC） |
| PCB 丝印与版本 | 待核对 | 待核对 |

两只的 `soc_id` 都是 206，revision 1.0，CPU part 为 `0xd03`。设备树的内存区为 512 MiB，内核报告 `MemTotal: 381596 kB`。eMMC 精确容量为 7,566,524,416 字节，根分区约 6.7 GiB，采集时可用约 5.5 GiB。

两只的内核版本都是 `6.4.0-rc4-jsbsbxjxh66-compile+`。设备树的 `compatible` 为 `jsbsbxjxh66,ufix0x` 和 `qcom,msm8916`，`model` 把 UFI-001C、001B、003、103X、W001 列在一起。Mac 看到的是 `HandsomeMod Device`（`18d1:d001`），ADB 中的 `Nexus_4 / mako` 来自调试服务。实物标签由逐只插拔确认。

**1917 的固件线索。** 机内 `/usr/local/sbin/` 的 `ufi103s-modem-test`、`ufi103s-modemmanager`、`ufi103s-usb-ssh-init` 逐文件 SHA-256 与 [ufi103s-debian 的三个脚本](https://github.com/maomomo-eth/ufi103s-debian/tree/5c65495b33ddad41328d9135d98b3f0b4541654e/assets/usb-ssh) 一致。该项目记录的 V02/V03 样机 eMMC 为 3,909,091,328 字节。本机可以参考其管理脚本和短信记录，选镜像还需要核对 PCB 丝印、原机分区表和设备树。[上游板型与容量](https://github.com/maomomo-eth/ufi103s-debian#2-硬件兼容性与限制)

**网络条件。** 两只都使用 wcn36xx，采集时开着 2.4 GHz 热点，信道 4，WPA-PSK，NetworkManager 报告 5 GHz 不可用。`usb0` 和 `wlan0` 的 IPv4 方式为 `shared`，IPv4 转发已开。内核编入 ECM、NCM 和 RNDIS，提供 WireGuard 和 TUN 模块。实际驻网频段、外网可达性和持续负载表现要逐机测试。

## 在 Mac 上复测

在终端安装或解压 [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools)，确保 `adb` 在 PATH 内。一次接一只，等 Debian 和 ModemManager 启动后执行对应命令。标签仅用于标记结果。

```sh
adb devices -l
sh identify.sh 1917

# 安全关机后换接 1679
sh identify.sh 1679
```

如果连接了多个 ADB 目标且序列号各不相同，可用 `sh identify.sh 1917 USB序列号` 指定目标。脚本兼容本机旧版 adbd，查询硬件、USB 功能、网络、基带、短信与语音接口。以 `Probe complete` 收尾表示脚本运行到了末尾。刚上电时如果看到 `No modem listed`，等基带启动后再查一次。脚本从 ModemManager 输出中只选取所需状态字段。

macOS 26.7.3（Intel）上可用 `ioreg -p IOUSB -w0` 检查枚举，再用 `networksetup -listallhardwareports` 和 `ifconfig -l` 对照插拔前后的网卡。1917 上已验证 ADB 能直连棒内的临时本地服务，可在 USB 网卡调通之前开发管理端。

## 出差

| 用法 | 前置条件 | 验收 |
| --- | --- | --- |
| USB 直连电脑 | 电脑能识别棒子的网卡模式 | 插入获址，DNS 与 HTTPS 工作，睡眠唤醒后能恢复 |
| Wi-Fi 热点 | 已验证 AP 模式、供电和加密 | 两台客户端同时传输，重启后热点和 LTE 恢复 |
| 随身路由器的 USB WAN | 路由器支持棒子当前的 USB 网络模式 | 路由器获得上游地址，Wi-Fi 客户端可用，拔插可重连 |
| 出差访问家中服务 | 家中主机运行 Tailscale 子网路由器或同类方案 | LTE 下只访问所需 Homelab 子网；如果需要家里作为公网出口，单独验证 Exit Node |

先用同一张 SIM、同一位置和 USB 口横向比较两只棒子。记录冷启到可用时间、连续传输时的掉线、睡眠唤醒、短会话延迟和流量消耗。选择 USB 接入更稳定的那只随身携带。运营商 NAT 或双重 NAT 场景下，优先实测由端点主动建立的连接。公开记录保留聚合指标，省略 SIM 与地址信息。

## Homelab

| 玩法 | 分工 | 验收 |
| --- | --- | --- |
| 备用 WAN | 棒子提供 LTE，OpenWrt 或 Linux 网关负责切换和回切 | 模拟上游断网及网线拔出，记录检测、恢复和回切耗时；限制备线上的大流量任务 |
| 带外管理 | LTE 棒接独立管理主机，管理主机运行 VPN | 主路由器停机时还能通过蜂窝链路访问指定管理面。管理主机、交换路径和供电都需独立验证 |
| 蜂窝质量监测 | 棒端只采集可用指标，常开主机承接 Prometheus/Grafana 或 MQTT/Home Assistant | 优先看注册状态、重连次数、RTT/丢包，以及能获取的 RSRP、RSRQ、SINR。应用层健康检查要能识别默认网关在线、实际互联网不可用 |
| SMS 实验 | 确定镜像和运营商支持本机短信后，用测试号码验证收发 | 只汇报测试结果，短信正文、验证码与号码留在本地 |
| 轻量 Linux 节点 | 可选做定时探测、MQTT 发布、串口桥或低频采集 | 核对剩余 RAM/eMMC，限制日志写入，测断电和重启恢复 |

第一版先把 LTE 当备线，路由器负责路由，Homelab 主机负责监控与 VPN。单独测试棒子自己跑服务的内存、存储和温升，再决定是否常驻。

可直接对照 [OpenStick-Dashboard](https://github.com/ptrinh/OpenStick-Dashboard) 的 Tailscale 管理、蜂窝状态和网络探测，用 [dongie-rs](https://github.com/derpyspike/dongie-rs) 研究信号历史、流量和掉线恢复。后者默认把短信读入内存后从模块或 SIM 删除，见 [短信处理逻辑](https://github.com/derpyspike/dongie-rs/blob/main/src/sms.rs)。

## 上游和可探索的项目

OpenStick-Builder 的 README 列出几个板型的设备树选项，包括 `yiming-uz801v3`、`thwc-ufi001c`、`thwc-uf896`、`jz01-45-v33` 和 `fy-mf800`。这些名称可用来对照实机输出。实物板号确认前，优先沿用各自已经启动成功的内核与设备树。

| 项目或资料 | 可以验证什么 |
| --- | --- |
| [OpenStick 上游](https://github.com/OpenStick/OpenStick) · [OpenStick-Builder](https://github.com/kinsamanka/OpenStick-Builder) | 查 MSM8916 移植历史与构建流程。Builder 分设 Debian 和 Alpine 分支，两只实机当前运行 Debian 12 |
| [HandsomeMod](https://github.com/HandsomeMod/HandsomeMod) · [msm8916-openwrt](https://github.com/hkfuertes/msm8916-openwrt) | 比较 OpenWrt 衍生方案、自带路由和 LuCI 的可能性，先核对构建目标与板型 |
| [kstick-router](https://github.com/caseypaite/kstick-router) | 在 OpenStick Debian 上探索路由管理界面、WAN 切换和 SMS 网关。上游面向 MSM8916 棒子和 MF800 便携路由器 |
| [UFI103S Debian 实机记录](https://github.com/maomomo-eth/ufi103s-debian) · [HMUF02-V05 板级资料](https://github.com/gargomoma/OpenStick_HMUF02-V05) | 单板移植参考，包括 MPSS 诊断和设备树变体。需要确认 PCB 版本才可参考相应镜像 |
| [postmarketOS 设备索引](https://wiki.postmarketos.org/wiki/Devices) · [msm8916-mainline](https://github.com/msm8916-mainline/linux) | 查 Snapdragon 410 板级支持和设备树。UFI001C、UZ801、UF896 可作为同类设备的检索关键词，仍需用丝印和设备树进行交叉比对 |
| [Linux USB gadget configfs](https://docs.kernel.org/usb/gadget_configfs.html) | 研究复合 USB gadget 和不同主机的 RNDIS/ECM/NCM 支持 |
| [ModemManager](https://modemmanager.org/) · [libqmi](https://gitlab.freedesktop.org/mobile-broadband/libqmi) | 根据镜像实际开放的控制接口验证注册、拨号、信号和短信能力 |
| [OpenWrt mwan3](https://openwrt.org/docs/guide-user/network/wan/multiwan/mwan3) | 在路由器端测试双 WAN 健康检查、切换和分流 |
| [Tailscale 子网路由](https://tailscale.com/kb/1019/subnets) · [Exit Node](https://tailscale.com/kb/1103/exit-nodes) · [WireGuard](https://www.wireguard.com/quickstart/) | 测试移动端回家、远程访问管理面，或由一个可达端点提供 VPN 汇聚 |
| [Prometheus Node Exporter](https://github.com/prometheus/node_exporter#textfile-collector) · [Home Assistant MQTT](https://www.home-assistant.io/integrations/mqtt/) | 把小体量的 LTE 健康数据送入现有 Homelab |
| [gpsd](https://gpsd.gitlab.io/gpsd/) · [ser2net](https://github.com/cminyard/ser2net) | GNSS 探索取决于板子是否引出定位能力、天线及镜像接口；串口桥需要确认板级引脚、电平与 USB/串口硬件 |

公开记录使用 1917 和 1679 两个标签。完整 USB 序列号、IMEI、ICCID、IMSI、电话号码、地址、ADB/SSH/VPN 密钥、原始分区镜像及含这些信息的日志留在本地。公开任何原始输出前先逐行查看。
