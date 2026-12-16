# 从出厂 Android 到 Debian 13 + Linux 6.12 与 MySticks 全接管完全指南

> 本文面向拿到一只**全新/二手原厂 Android 系统的 Qualcomm MSM8916（骁龙 410）随身 4G Wi-Fi 棒**的开发者与极客，提供从 **9008 (EDL) 备份保命 → 刷入基础 Debian → 升级社区新版 Debian 13 (Trixie) + 主线内核 Linux 6.12.1 LTS → 消除系统级瓶颈 → `MySticks.app` + `stickd` 完全接管** 的全流程复现手册。
>
> 所有脚本均内置于仓库 [tools/openstick-os/](../tools/openstick-os/)，文中每一项步骤均已在实机（`UFI103S` / `UFI001C` 引脚，8 GB eMMC）完整跑通验收。

---

## 目录

- [0. 硬件清单与所需工具/软件/镜像](#0-硬件清单与所需工具软件镜像)
- [1. 刷机前必读安全红线（核心踩坑总结）](#1-刷机前必读安全红线核心踩坑总结)
- [2. 阶段一：从老旧原厂 Android 刷入基础 Debian (EDL 9008)](#2-阶段一从老旧原厂-android-刷入基础-debian-edl-9008)
- [3. 阶段二：升级至 Debian 13 (Trixie) 与系统深度优化](#3-阶段二升级至-debian-13-trixie-与系统深度优化)
- [4. 阶段三：升级社区主线内核 Linux 6.12.1 LTS](#4-阶段三升级社区主线内核-linux-6121-lts)
- [5. 阶段四：MySticks 原生客户端完全接管（复刻主力棒体验）](#5-阶段四mysticks-原生客户端完全接管复刻主力棒体验)
- [6. 实机前后对比与验收清单](#6-实机前后对比与验收清单)
- [7. 常见故障与救砖回滚速查](#7-常见故障与救砖回滚速查)

---

## 0. 硬件清单与所需工具/软件/镜像

### 0.1 适用硬件核对

| 项目 | 已实测规格 | 说明 |
| --- | --- | --- |
| **SoC** | Qualcomm MSM8916（骁龙 410，4×Cortex-A53 `arm64`） | `soc_id = 206` |
| **RAM** | 512 MiB（Linux 可用约 372 MiB + 186 MiB `zram0`） | 无电池设计 |
| **eMMC** | **4 GB**（精确 `3,909,091,328` 字节）或 **8 GB**（如 V10008，精确 `7,566,524,416` 字节） | ⚠️ 两类容量刷机路径不同，见 [1.2 节](#12-emmc-容量差异4-gb-vs-8-gb) |
| **板型引脚（`6.12` 补丁目标）** | `thwc,ufi001c` / `UFI001B` / `UFI003` / `UFI103S` / `UFIX0X` | 蓝/绿/红灯 `GPIO 20/21/22`、实体键 `GPIO 37`、SIM MUX `GPIO 0/1/2/3`、MPSS `0x86800000` |
| **无线 & 基带** | `wcn36xx` 2.4 GHz Wi-Fi（AP/STA 双模）+ BT 4.1 `hci0` + LTE Cat4 | 常见外置实体 SIM 卡槽 + 板载 MFF2 贴片卡 |

> 如果你的棒子是 `UZ801 v3`（`msm8916-yiming-uz801v3.dtb`）或其他板型，阶段一/二/四完全通用；阶段三换 `6.12.1` 内核时请改用对应板型的 `.dtb`，切勿盲套 `ufi001c` DTB。

### 0.2 全部所需工具、软件与镜像来源

| 类别 | 组件 | 用途 | 获取方式 / 本仓库一站式 Release 镜像 |
| --- | --- | --- | --- |
| **一站式离线包（推荐）** | **本仓库 `v1.3.2` Release** | 直接下载 `MySticks-1.3.2-macos-arm64.dmg`、`6.12.1` 内核包、补丁版 DTB、脚本包与 9008 基础底包（含 `SHA256SUMS.txt`） | [GitHub Release v1.3.2](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2)（`rootfs-*.img.zst` 下载后执行 `zstd -d` 即还原原版镜像） |
| **9008 刷机工具** | `bkerler/edl` | EDL 9008 模式全盘/分区备份与刷写（推荐 Linux 宿主机或 USB 直通虚拟机） | [github.com/bkerler/edl](https://github.com/bkerler/edl) |
| **USB 调试与救砖** | `adb` + `fastboot` | ADB 管理、文件传输、`lk2nd` Fastboot 秒回滚 `boot.img` | macOS：`brew install android-platform-tools`；Debian/Ubuntu：`sudo apt install adb fastboot` |
| **基础 Debian 固件** | `ufi103s-debian`（4 GB 机）或 `OpenStick` / `OpenStick-Builder`（通用 / 8 GB 机） | 从原厂 Android 切换到 `lk2nd` + Debian 基础系统与 MPSS/WCNSS 固件 | 本仓库 [v1.3.2 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2) 已转存 `v2.2.0` 9008 基础包；上游：[maomomo-eth/ufi103s-debian](https://github.com/maomomo-eth/ufi103s-debian/releases) · [kinsamanka/OpenStick-Builder](https://github.com/kinsamanka/OpenStick-Builder) · [OpenStick/OpenStick](https://github.com/OpenStick/OpenStick) |
| **Debian 13 源** | Debian 13 (Trixie) `arm64` | 就地升级到现代 `ModemManager 1.24` / `NetworkManager 1.52` / `systemd 257` / `openssh 10` | 清华源 `https://mirrors.tuna.tsinghua.edu.cn/debian/`（`trixie`） |
| **主线 6.12 内核** | `linux-postmarketos-qcom-msm8916-6.12.1-r7.apk` | 社区最新 LTS 主线内核，解锁 6 路温度传感器与 `iptables raw` | 本仓库 [v1.3.2 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2) 已内置镜像；或清华镜像 `https://mirrors.tuna.tsinghua.edu.cn/postmarketOS/master/aarch64/`<br>SHA-256：`d9b576620ed47b1ccd84fa0413ab1de476127fac405e087c14cdfe094a195b4b` |
| **本仓库工具链** | `tools/openstick-os/*` | 备份、USB 反向代理、系统优化加固、DTB 补丁、`boot.img` 重打包与一键内核升级 | 随本仓库开源：[tools/openstick-os/](../tools/openstick-os/) |
| **macOS 控制端 + 棒端 Agent** | `MySticks.app` + 内嵌 `stickd` (`linux/arm64`) | 原生 macOS 菜单栏/主窗口管理、CDC NCM、Clash TUN 友好共存、回家分流、短信/通话、充电宝 Web 控制台 | [GitHub Releases DMG](https://github.com/Minorli/msm8916-openstick-lab/releases) 或本仓库 `sh MySticks/Scripts/build-app.sh release`（需 macOS 14+、Xcode CLI、Go 1.22+） |

---

## 1. 刷机前必读安全红线（核心踩坑总结）

下面 4 条全部来自真实刷机踩坑记录，**动手前务必逐条确认**：

### 1.1 射频校准与 NV 分区是“救命分区”，严禁跨机混刷

每只棒子出厂时在以下分区写入了与本机硬件唯一绑定的 IMEI、射频频段校准与 NV 参数：
- **`fsc`**、**`fsg`**、**`modemst1`**、**`modemst2`**、**`persist`**（外加底层启动链 `cdt`、`sbl1`、`rpm`、`tz`、`hyp`、`sec`、`aboot`、`boot`、`devinfo`）

**三条铁律**：
1. **未完成全盘/分区备份且通过 `sha256sum` 校验前，绝对不要写入任何分区！**
2. **绝不能把机器 A 的 `fsc`/`fsg`/`modemst1`/`modemst2`/`persist` 刷进机器 B！** 轻则无信号/IMEI 丢失，重则永久失联。
3. **在 9008 备份完成到正式写盘期间，切勿拔电重启回原厂 Android**，否则原厂基带会改写 `modemst1/2` 导致后续同机校验失败。
4. **所有备份目录必须放在 Git 仓库之外**（例如 `~/Library/Application Support/MySticks/Backups/`），绝不提交到公开仓库。

### 1.2 eMMC 容量差异（4 GB vs 8 GB）

市面上的同外观 MSM8916 棒子存在两种主流 eMMC 颗粒：

| 规格 | 精确字节数（常见实测） | 特点与刷机注意事项 |
| --- | --- | --- |
| **4 GB eMMC** | `3,909,091,328` 字节（约 3.64 GiB） | 如 `UFI103S_V02/V03` 标准版；可直接跑 `maomomo-eth/ufi103s-debian` 的整盘 `edl wf` 刷机向导（其脚本严格校验容量等于 `3,909,091,328` 字节，不符会自动安全拦截） |
| **8 GB eMMC** | `7,566,524,416` 字节（如 V10008，约 7.05 GiB） | 如本项目实测的 `1917` / `1679`（根分区可达 6.7 GiB）；**不能直接强行使用 4 GB 固定尺寸整盘镜像覆盖 GPT**，必须按分区写入（`aboot`/`boot`/`rootfs`）或在刷完基础镜像后执行 GPT 尾部修复 + `resize2fs` 扩容，否则白白浪费一半存储或触发备 GPT 校验失败 |

### 1.3 Android `modem.bin` ≠ Linux `/lib/firmware/modem.*`

- 原厂 Android 的 `modem` 分区（`modem.bin`）是一个 FAT 镜像，**不能直接 `dd` 进 Linux 根分区**。
- Linux 下高通 `qcom-q6v5-mss` 与 `qcom-wcnss-pil` 通过 `remoteproc` 读取根分区内的 **`/lib/firmware/mba.mbn`**、**`/lib/firmware/modem.mdt` + `modem.b00..b25`**、**`/lib/firmware/wcnss.mdt` + `wcnss.b00..b11`** 以及 **`/lib/firmware/wlan/prima/WCNSS_qcom_wlan_nv.bin`**。
- 只要基础 Debian 镜像自带了适配本机的 `/lib/firmware/*`（或从原厂 `modem.bin` 挂载提取到 `/lib/firmware/`），后续无论是升级 Debian 13 还是升级 Linux 6.12.1 内核，都**不要删除 `/lib/firmware/`**。

### 1.4 9008 断连与 USB 线/转接头注意事项

- 棒子是 USB-A 口，接 Mac Type-C 时**劣质转接头/廉价 Hub 会导致 9008 或 ADB 频繁掉线**；优先用单口直连转接头或直插主机 USB 口。
- 在 Linux KVM/VirtualBox 虚拟机刷 9008 时，设备从原厂 Android → 9008（`05c6:9008`）→ Debian（`18d1:d001`）每次重枚举都会变更 USB PID，需要重新穿透 USB 设备。

---

## 2. 阶段一：从老旧原厂 Android 刷入基础 Debian (EDL 9008)

> 如果你的棒子**已经刷好 Debian 11/12 + `lk2nd`**（插入电脑 `adb devices` 可见），可直接跳到 [阶段二](#3-阶段二升级至-debian-13-trixie-与系统深度优化)。

### 2.1 进入高通 EDL 9008 模式

任选其一：
- **实体按键法（最稳）**：拔下棒子 → **按住 SIM 卡槽旁边的微动按键不放** → 插入电脑 USB → 保持 2–3 秒后松手。
- **ADB 法**（若原厂 Android 已开 ADB）：
  ```bash
  adb reboot edl
  ```

在 Linux 宿主机验证识别到**且仅有一台**高通 9008 设备：
```bash
lsusb -d 05c6:9008
# 预期输出包含: Qualcomm, Inc. Gobi Wireless Modem (QDL mode)
```

### 2.2 必须执行：原机 9008 全盘与射频校准备份

使用 [bkerler/edl](https://github.com/bkerler/edl) 将原厂全部关键分区备份到 **Git 仓库外的私有目录**（以机身背贴 15 位 IMEI 命名，防止多棒混淆）：

```bash
export BACKUP="$HOME/openstick-backups/bak-<你的15位IMEI>"
mkdir -p "$BACKUP/partitions"

# 1. 打印原厂 GPT 分区表并记录精确 eMMC 容量（判断 4GB 还是 8GB！）
edl printgpt | tee "$BACKUP/gpt-original.txt"

# 2. 备份全盘镜像（保底救砖用）
edl rf "$BACKUP/original-full-emmc.bin"

# 3. 单独导出所有射频校准与启动链分区
for p in cdt sbl1 rpm tz hyp sec modemst1 modemst2 fsc fsg persist modem aboot boot devinfo; do
  edl r "$p" "$BACKUP/partitions/${p}.bin" || true
done

# 4. 生成并校验 SHA-256
(cd "$BACKUP" && sha256sum original-full-emmc.bin partitions/*.bin > SHA256SUMS && sha256sum -c SHA256SUMS)
```

检查 `original-full-emmc.bin` 字节数：
- `3,909,091,328` 字节 → **4 GB eMMC**，走下方 **路径 A**。
- 约 `7.5 GB`（如 `7,566,524,416` 字节）→ **8 GB eMMC**，走下方 **路径 B**。

### 2.3 刷入基础 Debian 系统

#### 路径 A：4 GB eMMC（`UFI103S_V02` / `V03`，`3,909,091,328` 字节）

直接使用已验证带 9008 掉线守护与整盘回读校验的 [`maomomo-eth/ufi103s-debian`](https://github.com/maomomo-eth/ufi103s-debian) 工具链：
1. 从本仓库 [v1.3.2 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2)（或上游 [v2.2.0 Release](https://github.com/maomomo-eth/ufi103s-debian/releases/tag/v2.2.0)）下载：
   - `ufi103s-debian-v2.2.0-base.tar.gz`（17 MB）
   - `rootfs-debian12-usb-wifi-ssh-vocat-mm-wifi.img.zst`（253 MB，zstd 压缩版）
2. 解压并校验 `rootfs` 原始 SHA-256（与上游 821 MB 镜像逐字节一致）：
   ```bash
   zstd -d rootfs-debian12-usb-wifi-ssh-vocat-mm-wifi.img.zst
   printf '%s  %s\n' '65fa6962951cafd1fc38d886d6e8df714904b61c2443cdfb7c4e436f3c31e2d6' \
     rootfs-debian12-usb-wifi-ssh-vocat-mm-wifi.img | shasum -a 256 -c -
   ```
3. 运行交互式向导（自动校验 IMEI、离线组装同机镜像、全盘写入、回写本机 `fsc/fsg/modemst1/modemst2` 并整盘回读校验）：
   ```bash
   ./flash.sh
   ```
   完成后重启，即进入基础 Debian 12（带 `lk2nd`、`aboot`、MPSS/WCNSS 固件与 USB/SSH 脚本）。

#### 路径 B：8 GB eMMC（或通用 `UFI001C` / `UFI103X` / `UZ801` 板型）

对于 8 GB eMMC（如 V10008），不要直接刷 4 GB 整盘镜像覆盖末尾备 GPT，推荐**保留原厂底层分区表 + 仅替换 `aboot`/`boot`/`rootfs`** 或使用社区 `OpenStick` 基础包配合 `fastboot` 写入并扩容：

1. 使用社区 `OpenStick` / `jsbsbxjxh66` / `OpenStick-Builder` 对应板型的 `aboot.img`（`lk2nd`）、`boot.img` 与 `rootfs.img`（`ext4`）。
2. 通过 `edl` 或 `lk2nd fastboot` 写入启动与系统分区（**切勿动 `fsc`/`fsg`/`modemst1`/`modemst2`/`persist`**）：
   ```bash
   # 在 9008 下写入 lk2nd (aboot) 与 boot（若原机 GPT 分区名一致）
   edl w aboot aboot-lk2nd.img
   edl w boot boot-debian12.img
   edl reset
   ```
   若已进入 `lk2nd` Fastboot（拔插按住按键或 `adb reboot bootloader`）：
   ```bash
   fastboot flash boot boot-debian12.img
   fastboot flash rootfs rootfs-debian12.img
   fastboot reboot
   ```
3. **8 GB eMMC 扩容根分区**（首次进 Debian 后执行，把 `rootfs` 从 3–4 GB 扩满到约 6.7 GiB）：
   ```bash
   # 在棒子上以 root 运行
   lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT,PARTLABEL
   # 若 rootfs 分区边界已覆盖至盘尾，直接在线扩 ext4：
   resize2fs /dev/mmcblk0p14
   # 若 GPT 仍按 4GB 截断，先安装 gdisk/parted 修复备 GPT 并拉满末分区后再 resize2fs：
   # sgdisk -e /dev/mmcblk0
   # parted -s /dev/mmcblk0 resizepart 14 100%
   # resize2fs /dev/mmcblk0p14
   df -h /
   ```

### 2.4 阶段一验收

插入电脑约 30 秒后确认：
```bash
adb devices -l
# 看到设备（出厂常见序列号 0123456789，PID 18d1:d001）
adb shell 'uname -a; cat /etc/debian_version; ls /lib/firmware/modem.mdt /lib/firmware/wcnss.mdt'
```
如安装有 `ufi103s-modem-test`，运行 `adb shell ufi103s-modem-test`，预期 `4080000.remoteproc: running`、`rmtfs: active`、`ModemManager: active`。

---

## 3. 阶段二：升级至 Debian 13 (Trixie) 与系统深度优化

本阶段把老旧的 Debian 12.1（2023 年软件包）就地无损升级为 **Debian 13 (Trixie)**，并消除开机 10–15 秒阻塞、冷启动 `sim-missing` 竞态、NM 1.52 热点 PMF 冲突、冗余服务与弱密码 SSH。

### 3.1 升级前先用 ADB 备份全部分区（留好 `boot.img` 回滚底牌）

在 Mac / Linux 宿主机运行本仓库脚本（强制拒绝写入 Git 目录，并做设备端 + 宿主机双端 SHA-256 校验）：

```bash
export SERIAL="<你的ADB序列号，例如 0123456789 或 openstick-1679>"
export BACKUP_DIR="$HOME/Library/Application Support/MySticks/Backups/$SERIAL/pre-trixie-6.12"

./tools/openstick-os/backup-stick.sh "$SERIAL" "$BACKUP_DIR"
```

确认末尾输出 `OK: Backup verified 100% intact`，且 `$BACKUP_DIR/partitions/boot.img`（64 MiB）已完整保存。

### 3.2 写入本机 SSH 公钥 & 为无 SIM 卡棒子建 USB 反向代理（可选但强烈推荐）

如果棒子还没插 4G 卡，或者你不想折腾 Wi-Fi 连接，只需把本机 SSH 公钥写入棒子，即可借由 **ADB 端口转发 + SSH 反向隧道 + 本仓库零依赖 `usb_http_proxy.py`** 让棒子直接借用电脑网络高速跑 `apt`（不碰电脑 Wi-Fi）：

```bash
# 1. 把本机 SSH 公钥写入棒子（确保已有 ~/.ssh/id_ed25519.pub，没有可用 ssh-keygen -t ed25519 生成）
PUBKEY="$(cat ~/.ssh/id_ed25519.pub)"
adb -s "$SERIAL" shell "
set -eu
mkdir -p /home/user/.ssh /root/.ssh
chmod 700 /home/user/.ssh /root/.ssh
grep -Fqx '$PUBKEY' /home/user/.ssh/authorized_keys 2>/dev/null || echo '$PUBKEY' >> /home/user/.ssh/authorized_keys
grep -Fqx '$PUBKEY' /root/.ssh/authorized_keys 2>/dev/null || echo '$PUBKEY' >> /root/.ssh/authorized_keys
chmod 600 /home/user/.ssh/authorized_keys /root/.ssh/authorized_keys
chown -R user:user /home/user/.ssh
iptables -w -C INPUT -i lo -p tcp --dport 22 -j ACCEPT 2>/dev/null || iptables -w -I INPUT 1 -i lo -p tcp --dport 22 -j ACCEPT
"

# 2. 终端窗口 A：启动本机临时 HTTP/HTTPS 代理（仅监听 127.0.0.1:18080）
python3 ./tools/openstick-os/usb_http_proxy.py 18080

# 3. 终端窗口 B：建立 ADB 转发 + SSH 反向隧道
adb -s "$SERIAL" forward tcp:12222 tcp:22
ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=15 \
    -R 127.0.0.1:18080:127.0.0.1:18080 -p 12222 user@127.0.0.1
```

> 若棒子已连 Wi-Fi 或 4G 可直接上网，跳过第 2、3 步并在下方 `apt-get` 命令中去掉 `Acquire::http::Proxy` 参数即可。

### 3.3 升级用户态至 Debian 13 (Trixie)

> **关键细节**：
> 1. 提前把 `/etc/udev/rules.d/90-nm-gadget-managed.rules` 固化到 `/etc/`，避免移除旧 Mobian 包后 `usb0` 不再被 NetworkManager 托管。
> 2. 使用 `apt-mark hold linux-adbd-utils` 锁定 USB Gadget/ADB 套件，避免被误删。
> 3. 升级完成后核对 `zram-tools` 是否仍为安装状态（`autoremove` 可能会把它误清），缺失则补装。

```bash
adb -s "$SERIAL" shell '
set -eu
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

# 1. 保留 USB gadget 托管规则，锁定 adbd 与当前内核包
mkdir -p /etc/udev/rules.d
cat << "EOF" > /etc/udev/rules.d/90-nm-gadget-managed.rules
SUBSYSTEM=="net", ACTION=="add|change", ENV{DEVTYPE}=="gadget", ENV{NM_UNMANAGED}="0"
EOF
apt-mark hold linux-adbd-utils || true
for k in $(dpkg-query -W -f="${Package}\n" "linux-image-*" "linux-headers-*" 2>/dev/null || true); do
  apt-mark hold "$k" || true
done

# 2. 停用旧 Mobian bookworm 源，切换至 Debian 13 (Trixie) 清华源
[ -f /etc/apt/sources.list.d/mobian.list ] && mv /etc/apt/sources.list.d/mobian.list /etc/apt/sources.list.d/mobian.list.disabled
cat << "EOF" > /etc/apt/sources.list
deb https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie main contrib non-free non-free-firmware
deb https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie-updates main contrib non-free non-free-firmware
deb https://mirrors.tuna.tsinghua.edu.cn/debian/ trixie-backports main contrib non-free non-free-firmware
deb https://mirrors.tuna.tsinghua.edu.cn/debian-security trixie-security main contrib non-free non-free-firmware
EOF

# 3. 两段式无交互升级（保留自定义配置）
APT_OPTS="-o Acquire::http::Proxy=http://127.0.0.1:18080 -o Acquire::https::Proxy=http://127.0.0.1:18080 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold"
apt-get $APT_OPTS update
apt-get $APT_OPTS upgrade --without-new-pkgs -y
apt-get $APT_OPTS full-upgrade -y

# 4. 安装必备工具（DTB 编译器、WireGuard、initramfs、zram）
apt-get $APT_OPTS install -y --no-install-recommends \
  device-tree-compiler wireguard-tools initramfs-tools zram-tools

apt-get autoremove -y
apt-get clean
cat /etc/debian_version
'
```

预期最终输出 `13.8`（或最新 Debian 13 点版本），并获得 `ModemManager 1.24+`、`NetworkManager 1.52+`、`libqmi 1.36+`、`systemd 257+`、`openssh-server 10.0+`、`bluez 5.82+`、`qrtr-tools 1.1+`、`rmtfs 1.1+`。

### 3.4 一键执行系统级优化与 SSH 加固

推送并运行本仓库的 [optimize-openstick.sh](../tools/openstick-os/optimize-openstick.sh)：

```bash
adb -s "$SERIAL" push ./tools/openstick-os/optimize-openstick.sh /tmp/optimize-openstick.sh
adb -s "$SERIAL" shell 'chmod +x /tmp/optimize-openstick.sh && /tmp/optimize-openstick.sh --harden-ssh --keep-bluetooth && rm -f /tmp/optimize-openstick.sh'
```

> 若作为纯 4G 出差棒不需要蓝牙，可把 `--keep-bluetooth` 改为 `--disable-bluetooth`。

**该脚本解决了实机体检中发现的 6 个真实系统级问题**：
1. **消除 10.8s–15.6s 冷启动瓶颈与 `sim-missing` 竞态**：旧版 `/usr/sbin/openstick-sim-changer.sh` 开机硬 `sleep 10`，再把已默认导通的 `sim:sel` 全关重开并强行卸载重载 `qcom-q6v5-mss` + 重启 `rmtfs`/`ModemManager`。优化后改为幂等检测：设备树已激活 `sim:sel=1` 时 0ms 直接退出。
2. **修复 Debian 13 (`NetworkManager 1.52`) + `wcn36xx` 热点无法开启的必踩大坑**：NM 1.52 默认对 WPA2 AP 开启 802.11w PMF（`WPA-PSK-SHA256`），高通 `wcn36xx` 驱动不支持 AP 模式 PMF，导致 `wpa_supplicant` 报 `nl80211: kernel reports: key setting validation failed`。脚本自动写入 `/etc/NetworkManager/conf.d/99-wcn36xx-no-pmf.conf`（`wifi-sec.pmf=1`）并修正现有 `WIFI` 配置。
3. **关闭零网卡的冗余 `systemd-networkd`**：NetworkManager 已接管全部网卡，`systemd-networkd` 仅空挂一个废弃的 `pan0` 蓝牙桥。
4. **关闭 4G 流量卡偷跑/磨 eMMC 的后台定时任务**：停用 `apt-daily*.timer`、`dpkg-db-backup.timer`、`e2scrub_all.timer`，保留 `fstrim.timer`。
5. **配置内存有界 `journald`**：`Storage=volatile` + `RuntimeMaxUse=16M`，避免日志频繁写爆廉价 eMMC。
6. **SSH 公钥独占加固**：按 OpenSSH **首匹配优先（first-match-wins）** 规则写入 `10-openstick-hardening.conf`（覆盖旧 `20-ufi103s-usb.conf` 的 `PasswordAuthentication yes`），仅在确认 `/home/user/.ssh/authorized_keys` 非空并通过 `sshd -t` 后才重载生效；同时放通 `lo` 接口 22 端口以便 `adb forward`，依然彻底封锁蜂窝口 `wwan0` 的 22 端口。

完成后关闭 3.2 节打开的临时代理与 SSH 反向隧道即可。

---

## 4. 阶段三：升级社区主线内核 Linux 6.12.1 LTS

### 4.1 为什么升到 `6.12.1-msm8916`？

相较于 2023 年的预发布旧内核 `6.4.0-rc4-jsbsbxjxh66-compile+`，升级到 postmarketOS 维护的社区主线 LTS **`linux-postmarketos-qcom-msm8916 6.12.1-r7`** 可直接获得：
- **解锁 6 路真实硬件温度传感器**（`CONFIG_QCOM_TSENS=y`：`modem-thermal`、`cpu0-1`、`cpu2-3`、`gpu`、`camera`、`pm8916`），`MySticks.app` 温度监控直接亮起；
- **补齐 `iptables raw` 表与完整 `nftables`**（`CONFIG_IP_NF_RAW=m` + `CONFIG_NF_TABLES=m`）；
- **原生保留全部关键驱动与实验能力**：`wireguard`、`usb_f_ncm`/`rndis`/`ecm`/`fs`/`hid`/`mass_storage`、`wcn36xx`、`btqcomsmd`、`qcom_q6v5_mss`、`zram`；
- 配合我们的 [patch-ufi001c-dts.py](../tools/openstick-os/patch-ufi001c-dts.py)，在主线 `msm8916-thwc-ufi001c.dtb` 上无冲突补回 **红/绿/蓝三灯默认触发器**（`mmc0`/`heartbeat`/`phy0tx`）与 **`sim:{sel,en,sel2,en2}` 软切节点**。

### 4.2 刷内核前的板型引脚确认（必检！）

在棒子上运行以下只读命令，确认 GPIO 引脚与 `UFI001C` 一致：
```bash
adb -s "$SERIAL" shell '
for d in /proc/device-tree/leds/*; do
  [ -f "$d/gpios" ] && printf "%-12s: " "$(basename "$d")" && od -An -tx4 "$d/gpios"
done
'
```
预期小端输出（第二列为 GPIO 号）：
- `led-b`: `14000000` (GPIO 20)、`led-g`: `15000000` (GPIO 21)、`led-r`: `16000000` (GPIO 22)
- `sim-sel`: `02000000` (GPIO 2)、`sim-en`: `01000000` (GPIO 1)、`sim-sel2`: `00000000` (GPIO 0)、`sim-en2`: `03000000` (GPIO 3)

### 4.3 一键构建、校验并刷写 `6.12.1` 内核

本仓库提供了一键脚本 [upgrade-kernel-6.12.sh](../tools/openstick-os/upgrade-kernel-6.12.sh)（自动完成下载 + SHA-256 校验 + **将 `.apk` 直接推送至棒子 Linux ext4 原地解压，彻底避免 macOS APFS 大小写不敏感覆盖 `xt_TCPMSS` 及生成 `._*` 隐藏文件** + `dtc` 反编译打补丁 + 预加载 USB Gadget 模块 `/etc/modules-load.d/openstick-usb.conf` + 生成 `initrd` + 重打包 `boot.img` + 写入后回读 SHA-256 校验）：

```bash
# 第一步：Dry-run 构建并检查 boot-6.12.1-msm8916-openstick.img（不写分区）
./tools/openstick-os/upgrade-kernel-6.12.sh \
  "$SERIAL" \
  "$BACKUP_DIR/partitions/boot.img"

# 第二步：确认镜像尺寸（约 24 MB << 64 MB boot 分区）与 cmdline 无误后正式刷入并重启
./tools/openstick-os/upgrade-kernel-6.12.sh \
  "$SERIAL" \
  "$BACKUP_DIR/partitions/boot.img" \
  --flash
```

> **如果重启后异常怎么秒救砖？**
> 拔下棒子进入 `lk2nd` Fastboot，一条命令还原 3.1 节备份的原厂 `boot.img`：
> ```bash
> fastboot flash boot "$BACKUP_DIR/partitions/boot.img"
> fastboot reboot
> ```

### 4.4 新内核验收

等待约 15 秒重启完成后执行：
```bash
adb -s "$SERIAL" shell '
uname -a
cat /etc/debian_version
systemd-analyze
for z in /sys/class/thermal/thermal_zone*; do printf "%-15s %-18s %s mC\n" "$(basename "$z")" "$(cat "$z/type")" "$(cat "$z/temp")"; done
for p in blue:wan green:wlan red:power; do printf "%-12s %s\n" "$p" "$(grep -o "\[[^]]*\]" "/sys/class/leds/$p/trigger")"; done
for p in /sys/class/leds/sim:*; do printf "%-12s %s\n" "$(basename "$p")" "$(cat "$p/brightness")"; done
iptables -t raw -S
'
```

---

## 5. 阶段四：MySticks 原生客户端完全接管（复刻主力棒体验）

到这里，你手里已经是一台运行着 **Debian 13 + Linux 6.12.1 LTS** 的高性能微型 ARM64 路由器。接下来让 `MySticks.app` + `stickd` 完成全自动接管。

### 5.1 安装或编译 `MySticks.app`（macOS 14+）

- **方式 A（最快）**：从 [GitHub Releases](https://github.com/Minorli/msm8916-openstick-lab/releases) 下载最新 `MySticks-*-macos-arm64.dmg`，拖入 `/Applications`。
- **方式 B（源码构建，自动编译内嵌 `linux/arm64` 版 `stickd` 并原子安装到 `/Applications/MySticks.app`）**：
  ```bash
  git clone https://github.com/Minorli/msm8916-openstick-lab.git
  cd msm8916-openstick-lab/MySticks
  sh Scripts/build-app.sh release
  open /Applications/MySticks.app
  ```

### 5.2 （推荐）自定义唯一 USB Gadget 序列号

出厂 OpenStick 的 ADB 序列号普遍硬编码为 `0123456789`；如果你有多只棒子，在 `/usr/sbin/linux-usb-gadget` 的 `gc -e` 前加入一行唯一序列号（例如按机身编号命名 `openstick-1917`）：

```sh
printf "openstick-xxxx" > "$CONFIGFS/strings/0x409/serialnumber" || true
```

### 5.3 在 `MySticks.app` 中配对并自动部署 `stickd`

1. 插上你的新棒子，打开 `/Applications/MySticks.app`。
2. 在左侧「设备」栏点击 **「+ 配对 USB 设备」**：
   - App 会先对新棒执行**只读硬件指纹核验**（读取 `/sys/block/mmcblk0/device/serial` 唯一 eMMC 串号并绑定独立本地转发端口，即使序列号仍为 `0123456789`、主机名仍为 `4G-wifi` 也能唯一识别）。
   - 确认配对后，App 自动执行三校验握手（`bundle_sha256` + 磁盘二进制哈希 + 内存 `/healthz` 自算哈希），静默推送并启用 `mysticks-agent.service`（`stickd`，常驻仅占 ~5–12 MB RAM），自动校准无电池 RTC 时钟。

### 5.4 一键切至 `CDC NCM + ADB` 与防冲突独立子网

1. 进入 **「网络」→「USB 网络模式」**，切换到 **`CDC NCM`**（macOS 原生免驱 USB 网卡，无需安装任何 RNDIS 驱动，实测 RTT ~1.5 ms）并确认保留。
2. 如需避免与其它棒子/路由器网段冲突，在 **「网络」→「USB 网关网段」** 修改为独享私有网段（如 `10.191.17.1/24`），`stickd` 会自动进入 90 秒试用期并在确认后同步更新 Option 121 与本地 ACL。
3. **无 Wi-Fi / 有 Wi-Fi 智能联动**：
   - 电脑连着酒店/公司 Wi-Fi 时，选 **「仅回家流量走 4G」**（Option 121 只下发家中子网路由，绝不抢占 Mac 默认上网）；
   - 电脑断开 Wi-Fi 时，`MySticks` 通过 `NWPathMonitor` 自动感知并切换为全量 4G 出口。
4. **日常本机登录棒内 Debian 13 的 3 种方式**：
   - **USB CDC NCM 免密 SSH（最推荐）**：`ssh user@10.191.17.1`（或你的 USB 网关 IP；如需 root 权限执行 `sudo -i`）。可在 Mac 的 `~/.ssh/config` 加入别名：
     ```sshconfig
     Host openstick
       HostName 10.191.17.1
       User user
       IdentityFile ~/.ssh/id_ed25519
     ```
     之后只需输入 `ssh openstick` 一键直连。
   - **ADB 应急直进 root（永不失联）**：`adb -s openstick-xxxx shell`（即使改坏网络或防火墙也始终可用）。
   - **充电宝热点登录**：手机或电脑连上棒子 Wi-Fi 热点后执行 `ssh user@10.42.0.1`（蜂窝口 `wwan0` 已由防火墙永久封禁 22 端口）。

### 5.5 配置 WireGuard 回家隧道与 Clash / VPN TUN 共存

1. 在家中网关（如 OpenWrt / 软路由）的 WireGuard 接口新增一个 Peer，建议把 Endpoint 指向自己的 DDNS 域名（如 `wg.example.com:51820`）并做好端口映射。
2. 在 `MySticks.app` 的 **「网络」→「回家隧道 (WireGuard)」** 中填入私钥、服务端公钥、隧道地址、Endpoint 与家中内网子网（如 `172.16.0.0/24`）。
3. 勾选 **开机自动拉起**，可随时在 **「直连 4G」/「仅回家分流」/「全局走家出口」** 三种模式间一键切换（`stickd` 自动配置 TCP MSS Clamping 防 PMTU 黑洞，且看门狗探测带 `SO_MARK` 绝不误杀全局出口）。
4. **与 Mac 本地 Clash Verge / VPN TUN 共存最佳实践**：
   - 在 Clash TUN 配置中确认 `route-exclude-address` 保留 RFC1918 私网（包含你的家庭网段 `172.16.0.0/24`、棒子 USB 网段 `10.191.17.0/24` 与热点网段 `10.42.0.0/24`），并在规则顶部加入 `IP-CIDR,172.16.0.0/24,DIRECT,no-resolve`（如有家庭自建域名一并加入 `fake-ip-filter`）。
   - `MySticks 1.3.2+` 已原生支持 Clash TUN 友好并行：当家庭网段实测直走 USB 网卡且未开启「全局走家」时，自检显示绿色并行状态，且断 Wi-Fi 时照常自动切全量 4G 为 Clash 提供底层物理出口；仅当 TUN 真的劫持了家庭网段，或棒端「全局走家」与 Mac TUN 构成双重代理时才触发橙色精准告警。

### 5.6 出差 & 充电宝独立热点终极配置

1. **充电宝自适应热点与手机 Web 控制台**：
   - 在 **「网络」→「热点与网页控制台」** 修改默认 Wi-Fi SSID/密码（摆脱公开默认密码 `12345678`），并设置网页访问 PIN 码。
   - 棒子插上充电宝后，`stickd` 看门狗感知非 USB 主机供电，自动拉起 2.4 GHz Wi-Fi 热点；手机/iPad 连接热点后访问 **`https://10.42.0.1:17943/`**（首次点过自签名证书警告）即可管理 4G、短信、流量与回家隧道。
2. **短信加密归档 & 远程推送**：
   - 在 **「通信」→「短信归档与推送」** 启用本地加密持久化归档与自动清 SIM 防满溢，按需配置 Bark / Webhook 远程转发验证码。
3. **出发前一键自检**：
   - 进入 **「出行」** 页运行合并自检（Mac 路由 4 项 + 棒端 13 项），确认全部绿灯即可带走长期稳定服役。

---

## 6. 实机前后对比与验收清单

以下为 `openstick-1917`（主力棒，插中国联通实卡 + WireGuard + CDC NCM）与 `openstick-1679`（实验棒）实测对比：

| 指标 | 升级前（Debian 12.1 + 6.4.0-rc4） | 升级后（Debian 13.8 + 6.12.1-msm8916） |
| --- | --- | --- |
| **系统版本** | Debian 12.1（2023 年未打补丁） | **Debian 13.8 (Trixie)** |
| **内核版本** | `6.4.0-rc4-jsbsbxjxh66-compile+` | **`6.12.1-msm8916` (LTS)** |
| **开机总耗时** | `18.97s`（1917）/ `24.63s`（1679） | **`13.55s`（1917）/ `12.90s`（1679）**（提速近 **50%**） |
| **`openstick-sim-changer`** | `10.84s–15.62s`（硬 `sleep 10` + 强行重载基带） | **`0ms`**（设备树直通，幂等跳过） |
| **硬件温度传感器** | 缺失（`/sys/class/thermal` 空） | **6 路全亮**（Modem/CPU×2/GPU/Camera/PM8916，`MySticks` 实时显示） |
| **`iptables raw` & `xt_TCPMSS`** | 缺失 `raw` 表 | **完整支持**（ext4 原地解压保留大小写模块，WireGuard + TCPMSS 零报错） |
| **4G LTE / CDC NCM / WireGuard** | 旧版栈 | **`1917` 实测**：联通 LTE 信号 100%、CDC NCM `10.191.17.1` RTT **1.30 ms**、Mac 直 ping 家中 `172.16.0.1` **53 ms 零丢包** |
| **ModemManager / libqmi** | `1.20.4` / `1.32.2` | **`1.24.0` / `1.36.0`** |
| **NetworkManager / BlueZ** | `1.42.4` / `5.66` | **`1.52.1` / `5.82`** |
| **Wi-Fi AP / STA** | AP 正常 | 关闭 `wcn36xx` 802.11w PMF 后 **AP 冷启动自动拉起、`https://10.42.0.1:17943/` 返回 200、STA 扫 13 个网络** |
| **三灯闪烁 & SIM MUX** | 正常 | **100% 保留**（`phy0tx`/`heartbeat`/`mmc0` + `sim:sel`/`sim:sel2` 实测读出 USIM） |
| **SSH 安全状态** | 公开弱密码可登录 | **仅 Ed25519 公钥登录**，密码登录已拒绝，蜂窝口 22 端口封禁 |
| **内存与 `stickd` 开销** | 269 MiB 可用 + 186 MiB zram0 | 269 MiB 可用 + 186 MiB zram0，`stickd v1.3.2` 常驻仅 **13 MB RSS** |

---

## 7. 常见故障与救砖回滚速查

| 症状 | 原因 | 解决方案 |
| --- | --- | --- |
| `ufi103s-debian` 脚本报错拒绝刷写（容量不匹配） | 你的棒子是 **8 GB eMMC**（约 7.5 GB），而脚本仅校验 4 GB（`3,909,091,328` 字节） | 改走本文 [2.3 路径 B](#路径-b8-gb-emmc或通用-ufi001c--ufi103x--uz801-板型) 按分区写入并 `resize2fs` |
| 升级 Debian 13 后 Wi-Fi 热点打不开，日志报 `nl80211: key setting validation failed` | NM 1.52 默认对 AP 启用 802.11w PMF，`wcn36xx` 不支持 | 执行 `nmcli con modify WIFI 802-11-wireless-security.pmf 1` 并写入 `/etc/NetworkManager/conf.d/99-wcn36xx-no-pmf.conf`（`optimize-openstick.sh` 已内置） |
| macOS 上解包 `kernel.apk` 后 `wg-quick` 报 `Extension TCPMSS revision 0 not supported` 或 `mkinitramfs` 报 `Exec format error` | macOS 默认 APFS 大小写不敏感，导致 `xt_tcpmss.ko.zst` 覆盖 `xt_TCPMSS.ko.zst`（以及同类 `xt_MARK`/`xt_CONNMARK`），且 macOS `tar` 附带 `._*` AppleDouble 文件 | **切勿在 macOS 本地解包内核模块**；直接把 `.apk` 推送到棒子的 Linux ext4（严格区分大小写）原地解压 `usr/lib/modules/6.12.1-msm8916` 并运行 `depmod -a`（`upgrade-kernel-6.12.sh` 已内置此安全做法） |
| 修改 `sshd_config.d/30-*.conf` 后 `sshd -T` 仍显示 `passwordauthentication yes` | OpenSSH 为**首匹配优先**，被 `20-ufi103s-usb.conf` 抢先命中 | 加固文件名必须排在 `20-*` 之前（如 `10-openstick-hardening.conf`） |
| 刷入新 `boot.img` 后无法开机或 ADB 不出现 | DTB 板型不匹配或 `initrd`/内核配置有误 | 拔插按住实体键进 `lk2nd` Fastboot，执行 `fastboot flash boot "$BACKUP_DIR/partitions/boot.img" && fastboot reboot` 秒级回滚 |
| 刷机后有 Wi-Fi 但无 4G 信号 / IMEI 为空 | 未恢复本机 `fsc`/`fsg`/`modemst1`/`modemst2` 或缺少 `/lib/firmware/modem.*` | 核对 `/lib/firmware/modem.mdt` 与 `dmesg \| grep remoteproc`；若校准分区被误覆盖，立即在 9008 下从**本机备份**还原 `fsc`/`fsg`/`modemst1`/`modemst2` |
