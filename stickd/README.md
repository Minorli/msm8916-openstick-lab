# stickd

面向 MSM8916 OpenStick 的常驻控制服务，使用 Go 标准库，交叉编译为 Linux arm64 可执行文件，systemd 内存上限为 64 MB。

## 核心能力（v1.3.13）

- 完整历史演进：[全流程刷机与 Debian 13 + 6.12.1 升级指南](../docs/FLASH_AND_UPGRADE_GUIDE.md) · [1.3 发布说明](../docs/RELEASE_1.3.md) · [1.0.2–1.2.0 发布说明](../docs/RELEASE_1.2.md) · [1.0.1 审查修复](../docs/RELEASE_1.0.1.md)。
- **v1.3.11–v1.3.13 新增与加固**：将 2.0 秒软件级 USB UDC 软拔插（`SoftReplugUSB`）扩展为 **`full ⇄ split` 及 `trial rollback` 双向全覆盖**，同时加固 `activateUSB(reload=true)` 链路载波翻转；配套 `MySticks v1.3.13` 环境自感知 Clash / Mihomo 联动（全自动 TUN 刷新、酒店认证助手、精准清理僵尸连接、三段延迟归因与回家劫持规则溯源）。
- **v1.3.10 新增与加固**：支持 `/api/v1/status?bg=1` 后台轮询（不重置活跃计时器、无人查看时稳守 15 秒低功耗采样档位，点击界面立即唤醒）；`SetHotspotEnabled(false)` 与 USB 闲置启动同步彻底 `nmcli radio wifi off` 关闭射频；看门狗自动通过 sysfs 软屏蔽无用蓝牙射频（`hci0`）。
- **v1.3.9 新增与加固**：从 `full → split` 切换时自动执行 1.5 秒软件级 USB Gadget UDC 软重插（`SoftReplugUSB`，完整重建 `functionfs` + `adbd` + `usb` 连接），无需物理拔插即可强制 macOS 与 Clash Verge / `mihomo` TUN 彻底释放 `en8` 并重绑回 Wi-Fi。
- **v1.3.7–v1.3.8 新增与加固**：内嵌手机 Web 控制台升级为完整双语（`EN / 中文`，自动识别浏览器语言并支持顶栏一键切换持久化）；看门狗运行时自动强制 `kernel.sysrq = 0`，根治 LTE 射频干扰耦合 `ttyMSM0` 串口引发的随机硬重启；配套 `MySticks v1.3.8+` Wi-Fi 假死自动接管与快速确认闭环。
- **v1.3.3–v1.3.6 新增与加固**：PM8916 30s 硬件看门狗、6 路温区遥测、独占 `evdev` 物理按键、`bam-dmux` 防休眠保活与智能阶梯基带自愈、`KillMode=process` 防升级阻塞；新增完整 `/api/v1/lab/*` 硬件实验箱（单端点复合 HID 键鼠、纯 Go 128M–2G 稀疏 FAT32 应急 U 盘、ACM 虚拟串口救砖、`nf_tables` TTL 伪装与热点访客限速/MAC 拉黑、白名单短信远程指令、QMI 邻区探测）与 `/api/v1/files/*` 零流量局域网流式快传（同步内置于手机 Web 控制台）。

[升级、测试及兼容性说明](../docs/ITERATION_0.8.md)。先读状态，再将返回的 `device_id` 放在写入请求头 `X-MySticks-Device` 中。POST 必须使用 JSON，发短信、拨号还需 `Idempotency-Key`。Wi-Fi 扫描已改 POST。网络试用调用 `POST /api/v1/network/trial`，90 秒内通过 `action=confirm` 确认，或用 `action=rollback` 提前恢复。

- **状态与遥测 API（`/healthz`, `/api/v1/status`）**：实时采集内存、存储、CPU 频率、运行时长、系统时钟、USB Gadget 功能、`udc_state`/`power_source`、`usb0`/`wlan0`/`wwan0` 流量计数与月度累计、Wi-Fi AP/STA 状态、SIM MUX GPIO、Option 121 与 Split-DNS 配置、WireGuard 状态、闪存保护状态及 ModemManager 遥测。
- **USB Gadget 安全热切换（`/api/v1/usb/protocol`）**：基于原生 Linux `configfs` 与 `systemd-run -p KillMode=none` 免插拔软切 `CDC NCM` / `CDC ECM` / `RNDIS` / `仅 ADB`，保留 `ffs.adb`、自动写入防抢 Mac Wi-Fi 默认保护并自带失败自动回退原厂配置。
- **纯棒内回家分流 + Split-DNS + TCP MSS 防黑洞（`/api/v1/routes/home`）**：
  - `split` 模式：置空默认网关（Option 3/6），仅下发回家子网，换任意新 Mac 零配置都不抢占 Wi-Fi；
  - `full` 模式：下发回家子网与 `0.0.0.0/0` 默认网关，无 Wi-Fi 时全量走 4G；
  - 支持条件 DNS 转发（`server=/domain/dns`）与自动幂等开启 `iptables -t mangle TCPMSS --clamp-mss-to-pmtu`，解决 4G + WireGuard PMTU 黑洞。
- **充电宝自适应热点看门狗（`powerbank.watchdog`）**：监测 `/sys/class/udc/*/state`，当插在充电宝或电源适配器（非 `configured`）超过 15 秒时自动拉起 2.4 GHz Wi-Fi 热点并尝试纯 IP SNTP 对时，杜绝出门失联。
- **内嵌移动端 Web 管理台**使用设备自签证书和管理 PIN。默认入口为 `https://10.42.0.1:17943/`，地址和 IP SAN 随实际热点网关变化。可在 Mac 网络页核对 SHA-256 指纹。
- **防变砖与安全护盾**：
  - 无电池 RTC 对时（`POST /api/v1/system/time`）+ 纯 IP SNTP 引导，防止 WireGuard 握手与 TLS 证书失败；
  - eMMC 闪存延寿（`POST /api/v1/system/flash-guard`，`journald Storage=volatile` 仅写 16 MB 内存）；
  - 配置文件与 WireGuard 配置严格 `0600` 权限，安全检查 SSH root 弱口令。
- **板载 Wi-Fi 双模与 SIM MUX 软切**：支持 2.4 GHz AP 热点 / STA 搜网客户端（`LC_ALL=C.UTF-8` + `nmcli -c no -t` 正确处理中文及转义字符 SSID），以及基于 `/sys/class/leds/sim:{en,sel,en2,sel2}` GPIO 的外置卡槽 ⇄ 板载贴片卡切换。
- **短信归档、Webhook 推送与 4G 假死自愈**：后台持久化归档短信至 `/opt/mysticks/data/sms.json`（AES-GCM 加密，目标保留 500 条，待投递记录和当前设备短信受保护）、可选自动清理旧 SIM 槽防满溢、支持 Bark / JSON Webhook 远程推送验证码；内置指数退避 4G 假死自愈看门狗与月度流量落盘。
- **内建 RFC 1928 SOCKS5 代理 + eUICC `lpac` 接口**：内建 `127.0.0.1:10808` SOCKS5 代理；预留 QMI UIM 1.36 `lpac` 消费级 eSIM 读写端点。

## HTTP REST API 一览

管理接口允许本地回环、USB 同网段直连和已验证的热点同网段客户端访问。热点客户端需使用 HTTPS，除 PIN 验证接口外，访问 API 请携带 `X-MySticks-PIN` 请求头。部分敏感操作仅限 Mac 通过 ADB 转发执行。

| 方法与路径 | 说明 |
| :--- | :--- |
| `GET /` | 内嵌移动端 / 桌面端 Web 管理台 |
| `GET /healthz`, `GET /api/v1/version` | 健康检查、版本号、运行态 ELF 实时自算 `sha256` 与能力列表 |
| `GET /api/v1/status` | 棒内全量遥测与运行状态 JSON |
| `POST /api/v1/auth/verify`, `GET/POST /api/v1/auth/pin` | 校验 / 查询 / 更新热点 Web 管理台 PIN |
| `POST /api/v1/system/time` | 同步系统 UTC 时间戳（偏差 >5s 自动校准） |
| `POST /api/v1/system/flash-guard` | 开关 `systemd-journald` 内存日志模式 |
| `POST /api/v1/wifi/hotspot`, `GET /api/v1/wifi/scan`, `POST /api/v1/wifi/connect` | AP 热点启停改密、STA 扫网与连接 |
| `POST /api/v1/routes/home` | 配置 Option 121 回家分流（`split`/`full`）、Split-DNS 与 MSS Clamping |
| `GET/POST /api/v1/vpn/wireguard` | 查询 / 保存 `/opt/mysticks/wg/home.conf` 与启停隧道 |
| `POST /api/v1/sim/switch` | GPIO 硬件切换外置实体卡槽 (`1`) / 板载贴片卡 (`2`) |
| `POST /api/v1/usb/protocol` | 安全热切换 USB Gadget 协议（`CDC NCM` / `CDC ECM` / `RNDIS` / `仅 ADB 调试`） |
| `POST /api/v1/modem/apn`, `POST /api/v1/modem/airplane` | 设置 APN / 开关飞行模式 |
| `POST /api/v1/sms/send`, `GET /api/v1/sms/archive`, `GET/POST /api/v1/sms/webhook` | 发短信、查归档、配 Bark/JSON Webhook 与自动清槽 |
| `GET /api/v1/euicc/info`, `POST /api/v1/euicc/download`, `POST /api/v1/euicc/profile` | `lpac` (`LPAC_APDU=qmi`) 消费级 eUICC 读写管理 |
| `POST /api/v1/socks5` | 启停内建 RFC 1928 SOCKS5 代理 |
| `GET /api/v1/diagnostics?preset=...` | 只读查询 `gadget` / `modem` / `qmi_services` / `qmi_routes` / `qmi_voice` / `routes` |
| `GET /api/v1/lab/cell-location` | （仅 Mac ADB）QMI 蜂窝服务小区与同频/异频邻区探测 |
| `POST /api/v1/lab/usb-gadget`, `POST /api/v1/lab/usb-drive/rebuild` | （仅 Mac ADB）复合启停 USB HID 键鼠、稀疏 FAT32 应急 U 盘（128M–2G，RO/RW）与 ACM 虚拟串口 |
| `POST /api/v1/lab/hid/jiggle`, `POST /api/v1/lab/hid/jiggler`, `POST /api/v1/lab/hid/type` | （仅 Mac ADB）HID 光标微移、45s 自动防锁屏与硬件键盘输入 |
| `POST /api/v1/lab/ttl`, `POST /api/v1/lab/hotspot-guard`, `POST /api/v1/lab/smart-heal` | （仅 Mac ADB）`nf_tables` 出口 TTL 伪装、热点访客限速/MAC 拉黑、智能基带故障自愈开关 |
| `GET/POST /api/v1/lab/sms-commands` | （仅 Mac ADB）配置白名单短信远程运维指令 |
| `GET /api/v1/files`, `POST /api/v1/files/upload`, `GET /api/v1/files/download`, `POST /api/v1/files/delete` | 零流量局域网流式文件快传（支持 Mac ADB 与热点 PIN 手机浏览器） |

## 原子部署、三校验同步与自动回滚

通过 [deploy/install-update.sh](deploy/install-update.sh) 实现全流程隔离与防变砖：

1. 所有文件隔离在 `/opt/mysticks/` 与 `mysticks-agent.service`，不污染 Debian 基础系统；
2. 安装前严格比对 `sha256sum` 并执行 `stickd.new --self-check` 验证架构和可执行性；
3. `MySticks.app` 端采用**三校验**：同时核对 `bundle_sha256`（二进制 + 脚本联合哈希）、棒内磁盘二进制真实 `sha256sum` 与运行中进程 `/healthz` 实时自算哈希；
4. 备份旧版为 `stickd.prev` 后原子替换，重启并在 6 秒内探活 `/healthz`；任何异常自动回滚旧版零失联；
5. 支持 `sh install-update.sh --uninstall` 仅卸载服务，保留归档、密钥、网络配置和用户文件。

## 本地测试与交叉编译

```sh
cd stickd
go test -v ./...
sh Scripts/build-agent.sh
```
