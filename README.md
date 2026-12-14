# MSM8916 OpenStick Lab

两只已刷 OpenStick 的高通骁龙 410 随身 Wi-Fi 实验记录。先辨认 1917 和 1679 的硬件与现有固件，再验证出差备用上网、Homelab 备用 WAN 和蜂窝网络监测。

## 设备与实测

| 实物标签 | 固件状态 | 实物板号 / 设备树 | 运行状态 |
| --- | --- | --- | --- |
| 1917 | 已刷 OpenStick，版本待查 | 待逐只核对 | 待验证 |
| 1679 | 已刷 OpenStick，版本待查 | 待逐只核对 | 待验证 |

**2026-12-14，macOS 26.7.3（x86_64）。** 主机 USB 树枚举到一只 `HandsomeMod Device`，VID:PID 为 `18d1:d001`，接口为 RNDIS 通信控制、RNDIS 数据和 ADB。系统当时未为其创建可用的 USB 网卡。USB 序列号与两个标签均未匹配，实物归属待确认。这组 USB 描述反映当前固件的 USB gadget 配置，不能用来判断 PCB 版本、LTE 频段或镜像兼容性。

### 逐只识别

1. 每次只接一只。记录外壳标签和 PCB 正反面丝印，优先记录板族、REV、内存与闪存料号。照片先遮盖二维码、IMEI 和完整序列号。
2. 在 macOS 上用 `ioreg -p IOUSB -w0` 看设备是否枚举，用 `ifconfig -l` 对比插拔前后的网卡列表。ADB 用 [Google Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools)。如果只有 RNDIS 而 macOS 没有网卡，可先走 ADB，或换到 Linux 主机检查 USB 网卡。ECM/NCM 是后续的兼容性实验，需要先确认实际固件支持并保留管理通道。
3. 运行下面的采集命令。脚本读取当前镜像、内核、设备树、内核报告的内存和块设备容量，以及网络接口名称。设备树反映已刷镜像选择的硬件描述，和实物丝印相互印证后再定板；内核可用内存也可能小于标称容量。

```sh
adb devices -l
sh identify.sh 1917
# 拔下 1917，只接 1679 后再运行
sh identify.sh 1679
```

如果有多个可选 ADB 目标，使用 `sh identify.sh 1917 USB序列号` 指定当前这只。出现 `unauthorized` 就在设备侧确认已有的调试授权方式。Linux 主机也可通过 `lsusb`、`ip -br link` 和内核日志对照。两个标签只是本项目的设备名，不能用来挑固件。

4. 确认现有连接模式后再测 LTE。若系统有 ModemManager，用 `mmcli -L` 查是否能看到 modem，再查看具体 modem 的注册和信号状态。板载 Qualcomm modem 也可能走 QRTR/QMI，由当前镜像的服务管理，或者由棒子自己拨号并向主机提供 USB Ethernet。主机看到 RNDIS 并不意味着还要在主机上重复拨号。
5. 分机记录 PCB、设备树 `compatible`、内核、可用内存、闪存容量、USB 网卡模式、Wi-Fi AP 是否可用、SIM 注册、是否能传输数据、冷启动和掉线恢复。频段以该板的可核对资料或实测注册结果为准。换内核/镜像前，再确认分区布局、备份方式和对应板型的恢复入口。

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

## 上游和可探索的项目

OpenStick-Builder 的 README 列出几个板型的设备树选项，包括 `yiming-uz801v3`、`thwc-ufi001c`、`thwc-uf896`、`jz01-45-v33` 和 `fy-mf800`。这些名称可用来对照实机输出。1917 和 1679 暂无可靠的公开板型映射。

| 项目或资料 | 可以验证什么 |
| --- | --- |
| [OpenStick 上游](https://github.com/OpenStick/OpenStick) · [OpenStick-Builder](https://github.com/kinsamanka/OpenStick-Builder) | 查 MSM8916 移植历史与构建流程。Builder 分设 Debian 和 Alpine 分支，现用镜像版本由实机识别 |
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
