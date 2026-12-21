<p align="center">
  <img src="Resources/AppIcon-1024.png" width="128" height="128" alt="MySticks App Icon" />
</p>

# MySticks

> **v1.3.7**（[v1.3.7 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.7) · [全流程刷机与升级手册](../docs/FLASH_AND_UPGRADE_GUIDE.md)）· 新增全栈专业双语支持（**English / 简体中文**，支持自动跟随系统语言与设置页零重启即时切换）与 RF-EMI 误触发 `SysRq` 随机重启永久修复（`kernel.sysrq = 0`）；延续全栈按棒独立持久化、可选容量稀疏 FAT32 应急 U 盘（128 MB–2 GB）、蜂窝出口 TTL 伪装、热点访客限速与 MAC 拉黑、USB 虚拟串口救砖口、HID 硬件键盘输入、白名单短信远程指令、零流量局域网快传、智能基带故障自愈、网络时间线分页与 7 项防抖 macOS 智能告警。
>
> 历史发布：[v1.3.0/1.3.1](../docs/RELEASE_1.3.md) · [v1.0.2–1.2.0](../docs/RELEASE_1.2.md) · [v1.0.1](../docs/RELEASE_1.0.1.md) · [v1.0.0](../docs/RELEASE_1.0.md) · [出行助手使用说明](../docs/ITERATION_0.8.md)。

面向 MSM8916 OpenStick 4G 随身棒（支持任意新棒通过 eMMC 硬件指纹只读配对接入）的纯原生 macOS 控制中心（SwiftUI + AppKit + Swift Charts），配套棒内轻量 Go Agent（[`stickd`](../stickd/README.md)）。

## 界面预览

<table>
  <tr>
    <td align="center" width="70%">
      <img src="Resources/screenshot-main.png" alt="MySticks 独立主窗口 · 概览" />
      <br />
      <sub><b>独立主窗口 · 概览</b>：5 分区侧栏、测速与实时速率曲线、14 天流量柱状图、SoC 温度与快捷控制</sub>
    </td>
    <td align="center" width="30%">
      <img src="Resources/screenshot-menubar.png" alt="MySticks 菜单栏下拉控制中心" />
      <br />
      <sub><b>菜单栏下拉控制中心</b>：常驻状态栏，链路速览、隧道出口 / 热点 / 蜂窝数据 / 飞行模式</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="70%">
      <img src="Resources/screenshot-travel.png" alt="MySticks 出行自检" />
      <br />
      <sub><b>出行 · 出发前自检</b>：Mac 真实路由与棒端 13+4 合并清单</sub>
    </td>
    <td align="center" width="30%">
      <img src="Resources/screenshot-web.png" alt="stickd 手机网页控制台" />
      <br />
      <sub><b>手机网页控制台</b>：独立供电时的底部 4 标签移动管理界面</sub>
    </td>
  </tr>
</table>

## 设计理念

- **棒子完全自治，Mac 零系统配置**：免驱网卡（CDC NCM + ADB）、回家分流路由（DHCP Option 121）、Wi-Fi AP/STA、SIM 软切与内建 SOCKS5 代理全部沉淀在棒子端，换任何一台新 Mac 无需修改系统设置、无需安装驱动、无需弹窗 `sudo`。
- **原生双形态体验**：独立主窗口（`NavigationSplitView`）+ 菜单栏常驻控制中心（`MenuBarExtra`），关闭主窗口后自动驻留菜单栏。
- **App 内嵌 Agent 自动同步**：编译时将 `linux/arm64` 版 `stickd` 与 `manifest.json`（含 `sha256` 和 `capabilities`）打入 `MySticks.app/Contents/Resources/agent/`；插上旧棒自动握手比对版本，支持一键原子升级、失败自动回滚与一键卸载。

## 已实现与实机验证的功能

| 模块 | 能力 | 1917 & 1679 实机状态 |
| :--- | :--- | :--- |
| **概览与遥测** | 实时读取主机名、Debian 13 / Linux 6.12.1 内核、6 路 SoC 温度、基带射频（RSRP/RSRQ/SINR）、内存、存储、CPU 频率、吞吐曲线；支持「演示模式」 | ✅ 1917 & 1679 实机验收 |
| **USB 免驱上网** | 免插拔软切 `CDC NCM + ADB`（保留调试口 + 失败自动回退 + 自定义防冲突网段 + 自动防抢默认网关保护） | ✅ macOS 原生免驱（1.30 ms RTT） |
| **回家分流 & Clash TUN 共存** | 纯棒内 Option 121 双模式（`split`/`full`）+ Split-DNS + TCP MSS；原生识别 Mac Clash/VPN TUN，分流回家无误报、仅在真实劫持或双重代理时告警，且断 Wi-Fi 照常自动接管 | ✅ 实机 + 单元测试全通过 |
| **Wi-Fi 双模** | 2.4 GHz 热点 AP 开关/SSID/改密（自动兼容 Debian 13 `NM 1.52` 关闭 `wcn36xx` PMF）/客户端列表 ⇄ STA 扫网并连接（支持中文 SSID） | ✅ Debian 13 + 6.12.1 实机验收 |
| **SIM 通路软切** | 基于板载 `sim:{en,sel,en2,sel2}` GPIO 在外置实体卡槽与板载贴片卡间切换 | ✅ 双棒 12 组组合 + 6.12.1 DTB 实测 |
| **本地 SOCKS5 分流** | 通过 `stickd` 内建 Go SOCKS5 + `adb forward` 暴露 `127.0.0.1:10808` | ✅ RFC 1928 握手通过 |
| **短信与通话** | 仿原生「信息」气泡界面 + AES-GCM 加密持久化归档 + 验证码提取 + Bark/Webhook 推送 + macOS 通知；拨号盘与语音能力边界说明 | ✅ 1917 联通实卡短信全链路验收 |
| **Agent 生命周期** | 三校验同步（`bundle_sha256` + 磁盘哈希 + 内存 `/healthz`）、`KillMode=process` 快速热更、故障自动回滚、新棒 eMMC 硬件指纹只读配对、干净卸载 | ✅ `1.3.4 → 1.3.5` 自动升级实测 |
| **硬件实验箱与智能告警** | 复合 USB HID 键鼠、128M–2G 稀疏 FAT32 U 盘、ACM 虚拟串口、TTL 伪装、热点限速/MAC 拉黑、白名单短信指令、零流量快传、QMI 邻区探测、时间线分页与 7 项智能告警 | ✅ 1917 全项实机 + 28 项单测全通过 |
| **防变砖与安全护盾** | 无电池 RTC 自动对时（误差 ≤1s）、一键在线备份 `fsg/fsc/modemst1/modemst2` 至本机 Application Support、eMMC 闪存延寿（`journald` 内存模式）、热点 Web PIN 保护 | ✅ 1917 & 1679 全部实机验收 |
| **自动化与隧道闭环** | 优先 `stickd` HTTP 毫秒直连、Mac 休眠唤醒自恢复、随 Mac Wi-Fi 断网自动切换 4G 接管（`NWPathMonitor`，零改 Mac 设置）、WireGuard 管理、短信归档与 Bark/Webhook 推送、eUICC `lpac` 接口 | ✅ 已完成并验证 |

## 构建与运行

前置条件：macOS 15+、Swift Command Line Tools（已验证 macOS 26.7.3 + Swift 6.3.3）、Go 1.22+（用于交叉编译棒内 `stickd`）与 `adb`（Android SDK Platform-Tools）。

```sh
cd MySticks
sh Scripts/build-app.sh release
open /Applications/MySticks.app

# 打包用于 GitHub Release 分发的压缩 DMG 与 SHA256SUMS.txt
sh Scripts/package-dmg.sh
```

构建脚本会自动完成：
1. 运行 `stickd` 全部 Go 单元测试并交叉编译 `linux/arm64` 静态二进制；
2. 生成 `AppIcon.icns` 与 `Resources/AppIcon-1024.png`；
3. 编译原生 `MySticks` SwiftUI 可执行文件，打包、ad-hoc 签名并原子更新 `dist/MySticks.app` 与 `/Applications/MySticks.app`。
