<p align="center">
  <img src="MySticks/Resources/AppIcon-1024.png" width="112" height="112" alt="MySticks App Icon" />
</p>

<p align="center">
  <a href="README.md">English</a> | <b>简体中文</b>
</p>

# MSM8916 OpenStick Lab

> **2026-12-27 · [v1.3.13 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.13)（Clash 深度联动四件套：酒店认证助手 + 精准清僵尸连接 + 三段延迟归因 + 回家劫持溯源）**：
> - **酒店 Captive Portal 一键挂起 TUN 认证助手**：遇到酒店手机号/网页认证时一键挂起 Clash TUN 并弹开认证页，每 3 秒经 `en0` 定向轮询（最长 3 分钟），认证通过、取消或超时均 **100% 自动恢复 TUN** 并触发外网就绪状态更新。
> - **切网精准清理公网僵尸连接**：`Split ⇄ Full 4G` 切换确认后自动通过 `GET/DELETE /connections/{id}` 清理残留公网长连接（AI 对话/SSH/浏览器 1 秒重连），**严格保留回家网段（`172.16.0.0/24` / `10.8.0.0/24`）、棒子管理 IP 与本机回环连接**。
> - **「谁慢了」三段延迟归因诊断**：并行实测酒店 Wi-Fi 物理直连（`en0`）、当前 Clash 活跃代理节点（`GET /proxies/{node}/delay`）与 4G 回家 WireGuard 隧道，直接给出瓶颈定责与可执行建议。
> - **回家网段劫持精准溯源**：实时审计 Clash `/rules` 与 `/connections`，点名命中家庭网段的具体规则编号与被劫持连接，提供「一键清理被劫持连接」与「一键复制排除配置 YAML」。
>
> **2026-12-27 · [v1.3.12 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.12)（环境自感知 Clash / Mihomo TUN 全自动联动）**：
> - **渐进式披露、对非 Clash 用户零打扰**：`MySticks` 自动只读检测本机是否安装/运行 Clash Verge / Mihomo；未安装时设置页完全隐藏，仅在检测到时按需显现「代理兼容」卡片（强制仅允许本机回环地址 `127.0.0.1`、Secret 仅存 macOS 钥匙串、内置一键「测试连接」）。
> - **零手动点击完成 `4G 全部流量 → 仅内网分流`**：用户主动开启联动后，在自动恢复或手动切回分流时，`MySticks` 自动通过 Clash 官方 `PATCH /configs` API 短暂关闭 TUN → 完成分流路由核验 → 无论成功或回滚均 100% 自动恢复 TUN → 实测默认协议栈 HTTPS 连通，彻底绕过 `mihomo` macOS 网卡监听缺陷（`#3510`），零 `sudo` 全自动闭环。
>
> **2026-12-27 · [v1.3.11 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.11)（双向 `SoftReplugUSB` + 切分流防黑洞护盾）**：
> - **双向软件级 USB 软拔插（`full ⇄ split` 与 `trial rollback` 全覆盖）**：将 `stickd` 的 2.0 秒 UDC 软解绑/重绑扩展至 `full → split`、`split → full` 及试用回滚全路径（同时加固 `activateUSB(reload=true)` 载波翻转），彻底消除 Clash Verge / `mihomo` TUN 切回分流时死绑 `en8`、或回切 4G 时死绑已断网酒店 `en0` 的双向黑洞。
> - **默认协议栈真实 HTTPS 探活防黑洞护盾**：自动恢复、菜单栏一键切换与网络页保存切至「仅内网分流」后，`MySticks v1.3.11` 强制通过 macOS 当前默认协议栈（穿透 Clash TUN）实测公网 HTTPS；无论是酒店 Wi-Fi 瞬断波动还是 Clash TUN 未自动切回，均**绝不确认黑洞**，立即触发 `SoftReplugUSB` 秒级回滚回 4G 保网（TUN 卡死场景附带 5 分钟自动退避与清晰操作通知）。
>
> **2026-12-25 · [v1.3.10 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.10)（深度降温降功耗：后台 CPU/D-Bus 唤醒降 6 倍 + 真关 Wi-Fi 射频 + 蓝牙软屏蔽）**：
> - **后台/失焦静默轮询降耗 6 倍（`?bg=1`）**：修复 `MySticks.app` 退到菜单栏或主窗口置于其它应用之后时仍持续重置 `stickd` 活跃计时器、导致棒子 24/7 按 2.5 秒高频执行 9 个子进程采集（~11% 常驻 CPU 消耗）的问题。`MySticks v1.3.10` 精准监听窗口焦点与最小化状态，非聚焦/退至菜单栏后自动携带 `?bg=1`，让 `stickd` 稳守 **15 秒低功耗采样档位**，点击窗口或菜单栏瞬间即时唤醒刷新。
> - **仅 USB 模式真关 Wi-Fi 射频 + 蓝牙 `rfkill` 软屏蔽**：关闭热点及 USB 闲置启动时自动执行 `nmcli radio wifi off` 彻底关停 `wcn36xx` 扫描发热（实测较开启 2.4 GHz 热点 **PMIC 降 ~17°C / 基带降 ~8°C**；开启热点、扫网或连接 STA 时自动重新打开射频并尽力下发 `14 dBm` 发射功率提示）；看门狗自动通过 sysfs 软屏蔽无用的蓝牙射频（`hci0`）。
>
> **2026-12-25 · [v1.3.9 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.9)（根治 Clash/mihomo TUN 在「全部流量 → 仅内网分流」切换后黑洞）**：
> - **棒端 1.5 秒软件级 USB UDC 重插（`SoftReplugUSB`）**：实机定位确认在 macOS 开启 Clash Verge（`verge-mihomo` `auto-detect-interface`）时，仅用 `ip link set usb0 down/up` 切回分流无法让 `mihomo` 释放已绑定的 `en8`，导致全网黑洞直到物理拔插。`stickd v1.3.9` 在 `full → split` 切换时自动执行 1.5 秒 USB Gadget UDC 软解绑/重绑（完整重建 `functionfs`、`adbd` 与 `nmcli con up usb`），无需物理拔插即可强制 macOS 与 Clash TUN 瞬间重绑回 Wi-Fi。
> - **Mac 端自动重连确认**：`MySticks v1.3.9` 在软重插后自动等待 ADB 回归、重建端口转发并确认分流配置，全程全自动无感切换。
>
> **2026-12-25 · [v1.3.8 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.8)（Wi-Fi 假死/Portal 穿透监测 + 无缝自动接管告警 + 菜单栏一键切流量）**：
> - **Wi-Fi 假死与酒店 Portal 过期自动监测**：开启「断网自动接管」后每 15 秒通过 macOS `IFSCOPE`（绑定 `en0`）穿透检测真实外网（绕过 4G 与 Clash TUN，零蜂窝流量），结合 Apple Captive 校验与 TLS 证书校验（`223.5.5.5` / `1.1.1.1`）及 2 次防抖状态机；酒店 Wi-Fi 假死或 Portal 过期时无需关 Wi-Fi 自动无缝切 4G，真外网恢复后自动回切「仅内网分流」。
> - **明确的「原因 + 动作」切换通知 & 前台通知修复**：自动接管与自动恢复均弹出清晰写明原因与动作的双语 macOS 通知；补齐前台横幅展示回调（`willPresent`）及设置页通知权限内联诊断。
> - **路由自动化与交互加固**：监听 Mac `willSleep / didWake` 避免休眠误切且绝不静默关闭用户开关；通过 `ipconfig getpacket` 16 秒轮询核验 DHCP 网关租约并自动确认（告别 90 秒静默回滚）；消除「网络 → 回家」假勾选状态，并在**菜单栏弹窗**与**概览快捷控制**新增一键切换「Mac 流量出口（仅内网分流 ⇄ 4G 全部流量）」。
>
> **2026-12-21 · [v1.3.7 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.7)（全栈专业双语 EN/中文 + RF-EMI 随机重启根治）**：
> - **专业全双语支持（English / 简体中文）**：
>   - **`MySticks.app`** 自动跟随 macOS 系统语言，并支持在「设置 → 通用 → 界面语言」中零重启即时切换（`跟随系统 / English / 简体中文`），覆盖全部 5 大视图、菜单栏、告警通知、自检与错误提示；
>   - **`stickd` 内嵌手机 Web 控制台** 自动识别浏览器语言，并在顶栏提供 `EN / 中文` 一键切换（持久化至 `localStorage`）；
>   - GitHub 根目录升级为面向全球开发者的专业英文 `README.md`，完整中文文档保留在 [README_ZH.md](README_ZH.md)。
> - **彻底根治 4G 射频干扰触发 `SysRq` 随机重启（`kernel.sysrq = 0`）**：定位并根治 UFI001C 在 LTE 切频/高功率发射时，浮空 `ttyMSM0` 串口 RX 焊盘耦合 RF 干扰产生伪 BREAK + 杂波字节，误触发 Debian 13 默认 `kernel.sysrq = 438` → `SysRq+b` 瞬间硬重启的问题；已同时写入 `stickd` 运行时守护与 `optimize-openstick.sh`（`/etc/sysctl.d/99-openstick-nosysrq.conf`）。
>
> **2026-12-21 · [v1.3.6 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.6)（全栈按棒独立持久化 +「硬件实验箱」完全体）**：
> - **Mac 端按设备独立持久化**：修复「断网自动接管（自动切 4G 开关与接管预算 MB）」、家庭域名解析输入、摆位对比采样记录、上次选中设备与诊断项重启丢失问题，改为按每只棒子独立持久化至 `UserDefaults`（演示模式隔离不污染真实配置）。
> - **可选容量稀疏 FAT32 应急 U 盘**：支持 **128 MB / 512 MB / 1 GB / 2 GB**（纯 Go 零依赖生成，512 MB 实占仅 ~20 KB，强制保留 ≥1 GB 系统余量），支持只读/可写切换与一键重建。
> - **`nf_tables` 网络护盾**：一键开启蜂窝出口 **TTL 伪装（65 / 64，含 IPv6 HopLimit）**防运营商热点检测；热点支持 **访客总限速（2/5/10/20 Mbps）**、客户端 MAC/信号/流量透视与一键拉黑踢出。
> - **USB 复合极客外设**：单端点复合 **HID 鼠标防锁屏 + 硬件键盘输入器**；新增 **USB 虚拟串口救砖口（`usb_f_acm` → `/dev/cu.usbmodem*`）**。
> - **离线自治与便携快传**：升级**智能基带故障自愈**（连续异常才阶梯恢复，每日深度重置 ≤3 次，无盲目定时重启）；新增**白名单短信远程指令**（`#状态/#重连回家/#重置基带/#热点开/#热点关/#重启`，自动忽略历史短信）；新增 **零流量局域网快传**（手机连热点打开 HTTPS Web 控制台与 Mac 免 4G 直传，流式读写不破 64 MB 内存上限）；**网络时间线分页**（每页 10 条）与设置页一键测试通知。
>
> **2026-12-21 · [v1.3.4 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.4)**：根治 6.12 内核 `bam-dmux` 自动休眠断流，新增 7 项防抖智能告警、冷启动友好状态、PM8916 硬件看门狗、物理按键接管与初代硬件实验箱。
>
> **2026-12-16 · [v1.3.2 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2)（Debian 13 + Linux 6.12.1 双棒实机验收 & 9008 离线底包）**：已在 `1917` 主力棒与 `1679` 实验棒全部完成 **Debian 13.8 (Trixie) + `linux-postmarketos-qcom-msm8916 6.12.1` + 补丁版 DTB** 升级与优化。大体积 9008 基础底包、6.12.1 内核 `.deb` 与补丁版 DTB 均长期托管于 `v1.3.2` Release，详见 [全流程刷机与升级手册](docs/FLASH_AND_UPGRADE_GUIDE.md)。
>
> **2026-12-15 · v1.3.1** 已完成 1917 实机原子升级与只读验收（`systemd` 加固、`preflight` 13+4 合并清单、空闲内存 12.4 MB），见 [1.3 发布说明](docs/RELEASE_1.3.md)。历史说明：[1.0.2–1.2 发布说明](docs/RELEASE_1.2.md) · [1.0.1 审查修复](docs/RELEASE_1.0.1.md) · [1.0 发布与验收](docs/RELEASE_1.0.md) · [出行助手与归档使用说明](docs/ITERATION_0.8.md)。

面向已刷 OpenStick（**Debian 13.8 Trixie arm64 + Linux 6.12.1 LTS**）的高通骁龙 410 随身 4G Wi-Fi 棒（实测样机 **1917** 主力棒 / **1679** 实验棒）的完整刷机升级指南、硬件实验记录与全栈控制方案。

目标：**「棒子完全自治，Mac 零系统配置」**——插上任意一台 Mac 免驱上网、与本机 Clash/VPN TUN 无冲突并行、智能分流回家、管理短信与通话；拔下来插充电宝自动变身随身 Wi-Fi + 手机 Web 控制台；回家接入 Homelab 做备用 WAN 与带外管理。

---

## 界面预览

<table>
  <tr>
    <td align="center" width="70%">
      <img src="MySticks/Resources/screenshot-main.png" alt="MySticks 独立主窗口 · 概览" />
      <br />
      <sub><b>独立主窗口 · 概览</b>：5 分区侧栏、测速与实时速率曲线、14 天流量柱状图、SoC 温度与快捷控制</sub>
    </td>
    <td align="center" width="30%">
      <img src="MySticks/Resources/screenshot-menubar.png" alt="MySticks 菜单栏下拉控制中心" />
      <br />
      <sub><b>菜单栏下拉控制中心</b>：链路路径速览、隧道出口 / 热点 / 蜂窝数据 / 飞行模式一键切换</sub>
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
      <sub><b>手机网页控制台（HTTPS :17943）</b>：充电宝场景底部 4 标签（状态 / 短信 / 网络 / 更多），支持 EN / 中文切换</sub>
    </td>
  </tr>
</table>

---

## 核心组件与仓库结构

```text
msm8916-openstick-lab/
├── MySticks/          # 原生 macOS 控制中心（SwiftUI + AppKit + Swift Charts，独立窗口 + 菜单栏，EN/中文双语）
├── stickd/            # 棒内极轻量 Go 常驻 Agent（linux/arm64 静态单二进制，实测常驻 ~5 MB RAM）
├── tools/openstick-os/# OpenStick 分区备份、USB 反向代理、系统优化加固、6.12 DTB 补丁与 boot.img 打包脚本
├── docs/              # 从原厂 Android 到 Debian 13 + 6.12.1 + MySticks 全流程刷机指南与历代发布说明
├── identify.sh        # 兼容旧版 adbd 的单机硬件 / 基带 / USB Gadget 只读采集脚本
├── macos.md           # Mac 接入、大疆一代 4G 模块方案对比、短信与双向通话调研指南
├── README.md          # 英文总览（全球默认入口）
└── README_ZH.md       # 中文完整总览、两只实机盘点、出差与 Homelab 实验手册
```

```text
Mac (MySticks.app v1.3.13 · 零系统配置 · Clash TUN 友好共存 · 7 项智能告警 · EN/中文双语)
  ├── USB CDC NCM / ADB Forward ──▶ stickd v1.3.13 (:17917)
  │     ├── Debian 13.8 (Trixie) + Linux 6.12.1 LTS (6 路温度 / PM8916 看门狗 / bam-dmux 保活 / kernel.sysrq=0 / 物理按键)
  │     ├── ModemManager 1.24 / QMI (LTE · 邻区探测 · 白名单短信指令 · SMS归档 · Webhook · Voice · lpac)
  │     ├── NetworkManager 1.52 / nftables (Option 121 分流 · TTL 伪装 · 热点限速/MAC 拉黑 · AP/STA)
  │     ├── Linux configfs (免插拔软切 CDC NCM/ECM/RNDIS + 复合 HID 键鼠 / 稀疏 FAT32 U 盘 / ACM 串口)
  │     ├── GPIO SIM MUX (外置实体卡槽 ⇄ 板载贴片卡)
  │     ├── 内建 SOCKS5 代理 (:10808) + WireGuard + TCP MSS 防黑洞 + 零流量局域网快传
  │     └── 充电宝自适应热点看门狗 + 内嵌双语 Web 控制台 (HTTPS :17943 · PIN 保护)
  └── 换插充电宝 ──▶ 手机连热点访问默认地址 https://10.42.0.1:17943/ 或 ssh user@10.42.0.1
```

### 快速开始

1. **全新老旧 Android 棒子从零开始**：按 [从原厂 Android 到 Debian 13 + 6.12.1 与 MySticks 全接管指南](docs/FLASH_AND_UPGRADE_GUIDE.md) 一步步完成 9008 备份刷机与升级（底层 9008 镜像、6.12.1 内核与补丁 DTB 托管于 [v1.3.2 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2)，最新版客户端与优化脚本托管于 [v1.3.13 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.13)）。
2. **安装或构建原生 macOS 客户端（自动编译、测试并嵌入 `linux/arm64` 版 `stickd`）**：

```sh
# 方式 A：直接从 GitHub Releases 下载 MySticks-1.3.13-macos-arm64.dmg 拖入 /Applications
# 方式 B：源码编译并自动原子安装到 /Applications/MySticks.app
cd MySticks
sh Scripts/build-app.sh release
open /Applications/MySticks.app
```

3. **插棒配对自动接管**：在 `MySticks.app` 点击「+ 配对 USB 设备」，App 通过每块板唯一的 eMMC 序列号完成只读核验、三校验静默推送 `stickd`（失败自动回滚）、自动校准无电池 RTC 时钟，并可随时免密 `ssh user@<USB网关IP>` 登录棒内 Debian 13。

> 详细文档：[从原厂 Android 到 Debian 13 + 6.12.1 与 MySticks 全接管指南](docs/FLASH_AND_UPGRADE_GUIDE.md) · [系统刷机/升级脚本](tools/openstick-os/README.md) · [MySticks 客户端文档](MySticks/README.md) · [stickd 棒内 Agent 与 API 文档](stickd/README.md) · [Mac 接入与双向语音调研](macos.md)

---

## 实机盘点与验收记录

两只样机均已完成 **Debian 13.8 (Trixie) + `linux-postmarketos-qcom-msm8916 6.12.1` + 补丁版 DTB** 升级与系统深度优化（开机耗时缩短近半、6 路 SoC/Modem 温度传感器全亮、`kernel.sysrq = 0` 防 RF-EMI 重启、`iptables raw` 与完整 `xt_TCPMSS` 就绪、NM 1.52 + `wcn36xx` 热点 PMF 冲突已修复、SSH 仅限 Ed25519 公钥登录、13 个底层分区均已双端校验备份至本机 `Application Support`）。

| 项目 | 1917（日常主力棒） | 1679（实验棒） |
| --- | --- | --- |
| SoC / CPU | MSM8916，4 核，最高 1 GHz | MSM8916，4 核，最高 1 GHz |
| RAM / eMMC | 512 MiB（373 MiB 可用 + 186 MiB zram0）/ V10008 8 GB（根分区 6.7 GiB） | 同左 |
| 系统 / 内核 | **Debian 13.8 (Trixie)**，`Linux 6.12.1-msm8916` (LTS) | **Debian 13.8 (Trixie)**，`Linux 6.12.1-msm8916` (LTS) |
| 开机耗时 / 温度 | `13.8s` / 6 路温度全亮（Modem/CPU/GPU/PMIC） | `12.9s` / 6 路温度全亮（Modem/CPU/GPU/PMIC） |
| 主机名 / USB 模式 | `wifi-1917` · 持久化 `CDC NCM + ADB`（`10.191.17.1/24`，RTT 1.30 ms） | `car-1679` · 支持 `CDC NCM/ECM/RNDIS + ADB` |
| 无线 / 蓝牙 | 2.4 GHz AP / STA 双模（`wcn36xx` PMF 已关），蓝牙已精简关闭 | 同左 |
| 蜂窝与隧道 | 中国联通外置 LTE 实卡 + WireGuard 回家（Mac `ping 172.16.0.1` ~53 ms） | 外置卡槽 + 板载 MFF2 贴片卡（支持软切） |
| 短信 / 语音 | QMI WMS 加密归档 + 收发已实机验收；VoLTE/CSFB 边界见 `macos.md` | QMI WMS 1.10、VOICE 2.1 |
| `stickd` 状态 | **`v1.3.9`** 实机在线，全双语 Web 控制台 / `nosysrq` / 全套实验箱已实测 | 接入自动升 `v1.3.9` |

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
