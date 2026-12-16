# OpenStick OS Toolkit (`tools/openstick-os`)

面向 Qualcomm MSM8916 随身 4G Wi-Fi 棒（实测板型：`thwc,ufi001c` / `UFI103S` / `UFIX0X`）的系统备份、系统优化、主线内核 `6.12` 设备树补丁与 Android `boot.img` 重打包脚本集合。

配合仓库完整手册 [docs/FLASH_AND_UPGRADE_GUIDE.md](../../docs/FLASH_AND_UPGRADE_GUIDE.md) 使用，可覆盖从**出厂 Android 原系统 → 9008 全盘/分区备份 → Debian 13 (Trixie) + Linux 6.12 主线 LTS → MySticks 全接管**的完整生命周期。

## 脚本清单

| 文件 | 作用 | 运行位置 |
| --- | --- | --- |
| `backup-stick.sh` | 通过 ADB 导出 13 个关键底层分区（含 `fsc`/`fsg`/`modemst1`/`modemst2`/`aboot`/`boot`）及系统配置，强制禁止写入 Git 目录，并执行设备端 + 宿主机双端 SHA-256 校验 | macOS / Linux 宿主机 |
| `usb_http_proxy.py` | 零依赖本机 HTTP/HTTPS `CONNECT` 代理，配合 `adb forward` + SSH 反向隧道，让无 SIM 卡的棒子直接借用宿主机网络完成 `apt` 升级，无需改动宿主机或棒子 Wi-Fi | macOS / Linux 宿主机 |
| `optimize-openstick.sh` | 幂等系统优化与加固：修复 `openstick-sim-changer.sh` 10 秒阻塞与冷启动重载基带竞态；关闭零网卡的 `systemd-networkd` 与耗流量定时任务；配置内存有界 `journald`；支持 `--harden-ssh` 公钥独占加固（`10-openstick-hardening.conf`，拒绝在无 `authorized_keys` 时关闭密码） | 棒子端 (`root`) |
| `patch-ufi001c-dts.py` | 动态解析并修补主线 `msm8916-thwc-ufi001c.dts`：恢复红/绿/蓝三灯默认触发器（`mmc0`/`heartbeat`/`phy0tx`），暴露 `sim:{sel,en,sel2,en2}` GPIO 软切节点并消除与 `remoteproc@4080000` 的 pinctrl 冲突 | macOS / Linux 宿主机 |
| `bootimg_tool.py` | 零依赖纯 Python Android `boot.img` (v0) 解包、DTB 提取与重打包工具，自动继承原机 `kernel_addr`/`ramdisk_addr`/`tags_addr`/`page_size`/`cmdline` 并重算 SHA-1 boot ID | macOS / Linux 宿主机 |
| `upgrade-kernel-6.12.sh` | 一键下载并校验 `linux-postmarketos-qcom-msm8916-6.12.1-r7.apk`（支持清华源），自动打 DTB 补丁、剔除 macOS `._*` 文件、生成 `initrd`、重打包并带回读 SHA-256 校验刷写 `boot` 分区（默认仅构建，`--flash` 才写入） | macOS / Linux 宿主机 |

## 安全红线

1. **绝不跨机混刷射频校准分区**：`fsc`、`fsg`、`modemst1`、`modemst2`、`persist` 与单台硬件唯一绑定，禁止提交 Git，也禁止把 A 机的备份刷给 B 机。
2. **先备份再换内核**：刷写新 `boot.img` 前必须先跑 `backup-stick.sh` 留存原机 `partitions/boot.img`；若新内核异常，可通过 `lk2nd` `fastboot flash boot partitions/boot.img` 立即回滚。
3. **不把本机备份目录放在 Git 仓库内**：`backup-stick.sh` 会自动拒绝向任何 Git 工作树写入数据。
