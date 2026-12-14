# 用 Mac 管理 OpenStick，能做到哪一步？

2026-12-14 · [两只棒子的硬件记录](README.md) · 1917 已复测，1679 仅完成基础盘点。

| 目标 | 能力与下一步 |
| --- | --- |
| 插入 USB 查看状态 | 两只均已通过 ADB 读取系统、网络和基带状态。1917 另已验证 Mac 能通过 ADB 访问棒内临时服务 |
| Mac 用 SIM 上网 | 两只都在运行 2.4 GHz 热点。插卡后先验证热点能否出网。USB 直连需要测试 NCM 或 ECM 与 ADB 组合 |
| 在 Mac 上收发短信 | 1917 的基带响应短信查询。插卡后先看 Messaging 接口，再分别验证接收和发送。1679 待做同样检查 |
| 来电、接听与挂断 | 1917 已暴露 Voice 接口，无卡时显示仅紧急呼叫。普通来电、接听和挂断待验证 |
| 用 Mac 麦克风和扬声器通话 | 同平台有双向语音实测。1917 当前缺少可用的通话声卡，用户态 IMS 路线还需要额外的控制接口或运营商支持。1679 待查 |

## Mac 怎么连

建议把拨号和 SIM 管理留给棒内 Debian。Mac 上的 SwiftUI 客户端可以先调用 ADB，后续也可以给棒内的本地 API 做界面。上网流量通过 USB 网卡或热点走。

```text
Mac 浏览器 / SwiftUI  ── ADB shell 或端口转发 ──  棒内服务 ── ModemManager ── QMI
Mac 网络接口         ── USB NCM/ECM 或 Wi-Fi ──  NetworkManager 共享 ── LTE
Mac 麦克风 / 扬声器   ── WebRTC 或 PCM 桥接   ──  用户态 IMS 或 q6voice
```

**1917 的 USB 管理已实测。** Mac 通过 `adb forward` 连接棒内一个仅监听回环地址的临时 TCP 服务，收到了预期测试数据。测试结束后已关闭服务并移除转发。内置 SSH 的 22 端口转发两次超时，机内规则只允许来自 usb0 与 wlan0 的 SSH 流量，回环访问会被丢弃。直接执行 `adb shell` 可用。[对应的启动脚本](https://github.com/maomomo-eth/ufi103s-debian/blob/5c65495b33ddad41328d9135d98b3f0b4541654e/assets/usb-ssh/ufi103s-usb-ssh-init.sh)

**USB 上网。** 1917 的 linux-adbd-utils.service 启动 /usr/sbin/linux-usb-gadget，实际启用 rndis 和 ffs.adb。这台 Mac 有 AppleUSBNCM 与 AppleUSBECM 驱动，但当前只识别出两只棒子的 USB 描述和 ADB，未生成对应网卡。优先尝试 NCM + ADB，再试 ECM + ADB。先通过 Wi-Fi 验证独立管理入口，保留原始启动配置和自动回退，再临时切换。需确认新接口仍由 NetworkManager 共享、Mac 获取地址、指定该接口能访问外网，并在睡眠唤醒后复测。[UFI103S 的 NCM + ACM + ADB 实现](https://github.com/brucekomike/openstick-trixie/blob/main/config/alpine-gadget/setup_gadget.sh) · [Linux configfs](https://docs.kernel.org/usb/gadget_configfs.html)

## Mac 终端只读复测

每次接一只。换接 1679 时把第一条命令中的标签换成 1679。下面的短信与通话列表可能包含本机隐私，结果留在本地。

```sh
sh identify.sh 1917
adb -d shell 'LC_ALL=C mmcli -m any --messaging-list-sms -J'
adb -d shell 'LC_ALL=C mmcli -m any --voice-status -K'
adb -d shell 'LC_ALL=C mmcli -m any --voice-list-calls -J'
```

有对象时，用列表末尾的数字替换示例中的 7 或 3，按需查看单条短信或一通电话的状态。

```sh
adb -d shell 'mmcli --sms=7 -J'
adb -d shell 'mmcli --call=3 -J'
```

1917 运行 ModemManager 1.20.4、NetworkManager 1.42.4，插件为 qcom-soc。棒内主控制口是 /dev/wwan0qmi0，另有 wwan0at0 和 wwan0at1。下面的命令通过现有 qmi-proxy 查询能力，适用于相同端口布局。

```sh
adb -d shell 'qmicli -p -d /dev/wwan0qmi0 --get-service-version-info'
adb -d shell 'qmicli -p -d /dev/wwan0qmi0 --wms-get-routes'
adb -d shell 'qmicli -p -d /dev/wwan0qmi0 --voice-get-config'
adb -d shell 'cat /proc/asound/cards'
```

- **短信**。1917 上 WMS 1.10 返回 6 条路由。无卡时 ModemManager 未发布 Messaging，查询返回 `modem not enabled yet`。插入已知能用的 SIM，核对注册状态和 Messaging，先收一条中文测试消息，再用自己的测试号码验证发出及到达。
- **语音控制**。VOICE 2.1 能读取配置，D-Bus 暴露 CreateCall、ListCalls、HangupAll。当前 `emergency-only: yes`，通话列表为空。插卡后先观察普通来电是否生成 Call 对象，再看能否接通和挂断。
- **双向音频**。1917 的 /proc/asound/cards 返回 `--- no soundcards ---`，/dev/snd 只有 timer。即使呼叫状态变为 active，仍要分别确认 Mac 能听见远端、远端能听见 Mac、挂断后能再次接听。内核支持 USB UAC 只解决了把音频设备呈现给 Mac 的一环。

## 优先研究的 GitHub 项目

| 项目 | 适合借鉴的部分 | 与本机的差异 |
| --- | --- | --- |
| [ufi103s-debian 短信实测](https://github.com/maomomo-eth/ufi103s-debian/blob/main/docs/SMS_TROUBLESHOOTING.md) | 最贴近 1917 的固件。作者在 V02/V03 上测试 VoCat，记录移动实体卡短信收发成功，电信样卡数据可用但短信收发失败 | 结论受基带、卡和网络影响。其 VoCat 独占端口流程会停用 ModemManager，同时需要上网时先试现有 D-Bus 接口 |
| [SimAdmin](https://github.com/3899/SimAdmin) | Debian 上用 ModemManager、Rust 和 Web 管理 SIM、信号、蜂窝连接、短信与通知，适合先从 Mac 浏览器使用 | 安装器会调整网络和 modem 服务。先核对当前配置，观察 512 MiB 设备的内存占用 |
| [dongie-rs](https://github.com/derpyspike/dongie-rs) | OpenStick 网页、JSON API、短信、Wi-Fi 和 WireGuard，适合对接 Mac 客户端 | [默认短信处理](https://github.com/derpyspike/dongie-rs/blob/main/src/sms.rs) 会把消息保存在 RAM 并从模块或 SIM 删除。需要留存时先调整处理逻辑 |
| [AirSimHub](https://github.com/Viper-Boss/AirSimHub) | UFI003、Debian 13、Linux 6.12.49。作者在一台设备和一张电信卡上确认浏览器拨出、来电与双向声音。[音频补丁](https://github.com/Viper-Boss/AirSimHub/blob/main/kernel/audio/nassimhub-incall-audio.patch) | [上海联通记录](https://github.com/Viper-Boss/AirSimHub/blob/main/docs/UNICOM-VOICE.md) 验证到呼叫接通和下行 PCM。适配脚本要求 thwc,ufi003，1917 的设备树与之不同 |
| [dongie-ims](https://github.com/derpyspike/dongie-ims) | 用户态 IMS + WebRTC，在 UZ801 v3、Orange ES 上有 VoLTE 来电回声测试。可探索浏览器接电话、SIP 分机和语音信箱 | 外呼仍待运营商实测。VoLTE 方案需额外的 RPMSG 控制端点，详见下文 |
| [msm8916-openwrt 语音指南](https://github.com/akbar-npj/msm8916-openwrt/blob/main/Docs/Modem%20Stability/221_VOLTE_GUIDE.md) | 作者在 HM-MIFIB-V12 验证 IMS 注册、VoLTE 和双向 PCM，包含 q6voice、Asterisk 与 LuCI 配置 | 属于另一款板子的 OpenWrt 实现，适合研究内核和音频路径 |
| [Sigmo](https://github.com/damonto/sigmo) | QMI、MBIM、短信及 IMS。可参考 [高通 410 的端口检查](https://github.com/damonto/sigmo/blob/main/internal/pkg/modem/qualcomm410.go) | 专用模式要求 qmi_rmnet0 和 qmi_rmnet1。1917 目前两者都缺。VoLTE、VoWiFi 另需 Pro 授权和运营商支持 |

### 1917 的两条通话路线

1. **基带处理 VoLTE，Linux 导出音频。** 先核对实际 IMS 注册和语音服务，再研究 AirSimHub 的 q6voice、ALSA 和浏览器音频桥。1917 的内核未启用 CONFIG_SND_SOC_QCOM，现有系统缺少通话 PCM 设备。其他板型的整盘镜像和基带不能据此判断兼容。
2. **棒内软件处理 IMS，Mac 用 WebRTC。** dongie-ims 可以在用户态处理语音，绕开本机声卡。其 VoLTE 实现用 DATA5 做普通数据，另开一条 IMS 连接。1917 可见 DATA6_CNTL 和 wwan1，但只有一个 QMI 控制节点，CONFIG_RPMSG_CTRL 未启用，也没有 /dev/rpmsg_ctrlN。需先解决第二条连接。VoWiFi 可以单独评估，取决于运营商开通情况和 SIM 配置。浏览器还需能通过网络访问媒体 UDP 端口，仅转发网页 TCP 端口只够管理和信令。[上游实现与实测范围](https://github.com/derpyspike/dongie-ims#volte)

## 大疆一代模块的 Mac 方案

- [DJOneHubNative](https://github.com/cr-zhichen/DJOneHubNative) 用 SwiftUI 与 Go 实现短信、来电、拨号、网络分流和音频桥接。可借鉴界面和本地服务分工，设备后端改接棒内 ModemManager。
- [dji-4g-manager](https://github.com/zhengchangr/dji-4g-manager) 适合参考 SwiftUI 状态页、短信会话、通知和 USB 上网切换。该项目功能集中于数据和短信。
- [dontmove-kit](https://github.com/SheldonJoO/dontmove-kit) 展示常开 Mac、QDC507、USB 声卡和 SIP 软电话的组合，适合 Homelab。它依赖模块专用语音驱动和 PCM 桥，1917 还需先打通音频。

出差场景先用同一张卡对比两只的驻网、热点和短信，再试 NCM。家用场景可以让棒子接 Linux 网关做备线，常开主机负责管理界面和监测。等其中一只通过双向语音验收后，再把 SIP 话机接入家庭网络。
