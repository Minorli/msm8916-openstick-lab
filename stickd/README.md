# stickd

面向 MSM8916 OpenStick（Debian 12 arm64）的极轻量常驻控制代理。采用纯 Go 标准库实现（零外部依赖），静态交叉编译后单文件约 6.3 MB，实机常驻内存约 7 MB RSS（systemd 限额 64 MB）。

## 核心能力

- **状态与遥测 API（`/healthz`, `/api/v1/status`）**：读取系统内存、存储、CPU 频率、运行时长、USB Gadget 功能、`usb0`/`wlan0`/`wwan0` 流量计数、Wi-Fi AP/STA 状态、SIM MUX GPIO、Option 121 配置及 ModemManager 状态。
- **USB Gadget 安全热切换（`/api/v1/usb/protocol`）**：基于原生 Linux `configfs` 与 `systemd-run -p KillMode=none` 软切换 `CDC NCM` / `CDC ECM` / `RNDIS` / `仅 ADB`，保留 `ffs.adb` 并自带失败自动回退原厂配置。
- **纯棒内回家分流（`/api/v1/routes/home`）**：通过 `/etc/NetworkManager/dnsmasq-shared.d/mysticks-home-routes.conf` 下发 RFC 3442 DHCP Option 121：
  - `split` 模式：置空默认网关（Option 3/6），仅下发回家子网，换任意新 Mac 零配置都不抢占 Wi-Fi；
  - `full` 模式：下发回家子网与 `0.0.0.0/0` 默认网关，无 Wi-Fi 时全量走 4G。
- **板载 Wi-Fi 双模控制（`/api/v1/wifi/*`）**：支持 2.4 GHz AP 热点开关/改密，以及 STA 客户端模式扫描与连接（`LC_ALL=C.UTF-8` + `nmcli -c no -t` 正确处理中文及特殊字符 SSID）。
- **硬件 SIM MUX 软切（`/api/v1/sim/switch`）**：基于 `/sys/class/leds/sim:{en,sel,en2,sel2}` GPIO，在「外置实体 SIM 卡槽」与「板载贴片卡」间断电切换并自动重载 ModemManager。
- **内建 RFC 1928 SOCKS5 代理（`/api/v1/socks5`）**：默认仅监听回环 `127.0.0.1:10808`，配合 `adb forward` 为 Mac 提供按应用/域名分流的 4G 出口。
- **充电宝自适应热点看门狗（`powerbank.watchdog`）**：监测 `/sys/class/udc/*/state`，当插在充电宝或电源适配器（非 `configured`）超过 15 秒时，自动拉起 2.4 GHz Wi-Fi 热点（`WIFI`），避免在电脑上关过热点或切过 STA 后出门失联。
- **零依赖内嵌移动端 Web 管理台（`web.ui`，`http://10.42.0.1:17917/`）**：通过 Go `//go:embed` 内嵌单页原生 HTML/JS（约 10 KB，无需 Nginx/Node），仅放行回环、`wlan0`（`10.42.0.0/24`）与 `usb0`（`192.168.68.0/24`）私网访问，严禁 `wwan0` 公网侧访问；出门插充电宝时手机连 Wi-Fi 浏览器即可切 SIM、搜 Wi-Fi、改分流、看短信与诊断。
- **只读诊断（`/api/v1/diagnostics`）**：按预设安全查询 `configfs`、`mmcli`、`qmicli` 与路由表。
- **P0 防变砖与安全护盾（v0.5.0）**：
  - `POST /api/v1/system/time` + 纯 IP SNTP 引导（解决无 RTC 电池时钟漂移导致的 WireGuard 握手与 TLS 证书失败）；
  - `POST /api/v1/system/flash-guard`（一键 `journald Storage=volatile` 仅写 16 MB 内存，延缓 eMMC 磨损）；
  - 热点共享保护 PIN 鉴权（`10.42.0.0/24` 访问 API 需携带 `X-MySticks-PIN`，回环与 USB 直连免输；`/opt/mysticks/config.json` `0600` 权限）。
- **P1/P2 网络、短信持久化与 eUICC（v0.5.0）**：
  - 自动幂等开启 `iptables -t mangle TCPMSS --clamp-mss-to-pmtu`，解决 4G + WireGuard PMTU 黑洞；
  - 支持回家内网域名 Split-DNS 条件转发与棒内 WireGuard 配置管理（`/api/v1/vpn/wireguard`）；
  - 后台短信归档（`/opt/mysticks/data/sms.json`）、可选自动清理 SIM 旧槽位防满溢、Bark / JSON Webhook 远程推送；
  - 4G 假死自愈看门狗（带指数退避）+ 月度 `wwan0` 流量持久化（`/opt/mysticks/data/traffic.json`）；
  - `lpac` QMI UIM 1.36 eUICC 读写接口（`/api/v1/euicc/*`）。

## 原子部署、版本握手与自动回滚

通过 [deploy/install-update.sh](deploy/install-update.sh) 实现全流程隔离与防变砖：

1. 所有文件隔离在 `/opt/mysticks/` 与 `mysticks-agent.service`，不污染 Debian 基础系统；
2. 安装前严格比对 `sha256sum` 并执行 `stickd.new --self-check` 验证架构和可执行性；
3. 备份旧版为 `stickd.prev` 后原子替换，重启服务并在 6 秒内探活 `http://127.0.0.1:17917/healthz` 核对新版本 `sha256`；
4. 若启动崩溃或健康检查失败，自动回滚 `stickd.prev` 并拉起原版服务；
5. 支持 `sh install-update.sh --uninstall` 一键干净卸载。

## 本地测试与交叉编译

```sh
cd stickd
go test -v ./...
sh Scripts/build-agent.sh
```

输出产物会写入 `MySticks/Resources/agent/`（已加入 `.gitignore`），并在执行 `MySticks/Scripts/build-app.sh` 时自动嵌入 `MySticks.app/Contents/Resources/agent/`。
