# MySticks 与 stickd 补充审查及迭代建议

2026-12-15 · 基于 `main@4ba0a68`。该提交相对 [原报告](REVIEW_REPORT.md) 的代码基线 `738ccb1` 只新增了报告。以下是独立复核与建议，此处保留迭代前的结论，行号按该提交计算。实施进度见 [v1.0 验收](RELEASE_1.0.md) 和 [v0.8 验收](ITERATION_0.8.md)。

**我最看好的是“出差时保留酒店 Wi-Fi，同时经自己的 4G 回家”。** 这套组合已经有很好的实地记录。下一版最有价值的体验是让人放心把棒子留在充电宝上、让别人连热点、随时拔插第二只棒。为此，我会把原计划中的初始化向导、扩展自动重拨和多棒切换往后排一轮，先保证不会丢短信、不会擅自联网、不会改错设备。

## 证据与边界

- **基线**。已有 Go 测试 13 个，agent 12 个、SOCKS5 1 个。`go test -count=1 -coverprofile=… ./...`、`go vet ./...`、原套件 `go test -race -count=1 ./...` 及 Linux arm64 交叉编译通过。语句覆盖率为 agent 25.7%、SOCKS5 35.4%、整体 25.5%。三个后台守护入口、制式切换和 WireGuard 出口切换在这次基线里均为 0%。Swift 6.4.2 配 MacOSX26.sdk 构建通过，有两条链接搜索目录缺失警告。Swift 包无测试目标。
- **离线复现**。在临时副本追加 13 项 Go 检查，11 项触发断言或竞态检测，2 项记录数量与顺序。Swift 临时副本保留 Store 的决策代码，替换 HTTP、ADB、日志、备份路径，关闭自动轮询。以下“复现”表示观察到了错误状态或动作请求。模拟发送、删除和拨号都没有触达真实设备。
- **源码判断**。从调用链可以确认分支行为。涉及网络是否中断、真实费用、设备启动脚本、信号、温度及功耗的结论仍需上机。本轮没有连接两只棒、执行安装卸载、操作 SIM 或更改网络。

## 一、优先修复可能造成损失的路径

### 1. 短信先确认归档，再允许清槽

**复现**。开启自动清理，提供 15 条不同的模拟短信，让归档目录不可写。首轮后内存 15 条、重读磁盘 0 条，模拟基带收到 **10 次删除请求**。另一次用同一临时 ID 对应两条不同历史消息，删除其中一条后两条都消失。模拟基带拒绝删除时，接口仍返回 200，本地归档也被移除。

[归档与删除](../stickd/internal/agent/sms_store.go#L75)先修改内存和去重集合，忽略写盘错误。[清理任务](../stickd/internal/agent/watchdog.go#L269)按列表位置保留最后五条，未确认时间顺序和持久化结果。[手动删除](../stickd/internal/agent/server.go#L603)忽略基带错误，归档按稳定键或临时 ID 任一匹配删除。

- 第一版先在存储异常时停止清槽。用副本构建变更，文件写入、同步和替换成功后再发布内存状态。每次只清理已确认落盘且能和当前 SIM、当前槽位内容匹配的旧消息。
- 归档使用独立消息 ID，临时槽号只用于当次操作。分别显示“已从归档删除”和“已从设备删除”。磁盘恢复后应能补存。
- **验收**。模拟写失败时删除请求为零。跨卡、基带重启、ID 复用和乱序输入均不得误删。建议修复前保持自动清槽关闭。

### 2. HTTP 超时后，短信和电话可能执行两次

**Swift 模拟复现**。[短信发送](../MySticks/Sources/MySticks/Services/StickStore.swift#L1183)和[拨号](../MySticks/Sources/MySticks/Services/StickStore.swift#L1269)遇到超时都会再提交一次 ADB 请求。挂断指定通话失败时，备用动作扩大为挂断全部。请求可能已经在棒子上成功，只有响应丢失。实际是否重复送达取决于设备和运营商。

- 读请求可换通道。写请求仅在确定尚未提交时换通道。发短信、拨号带操作 ID，棒端记录受理状态和结果。若基带已执行但结果尚未落盘，显示“结果待确认”，先查询，不自动重发。单通话操作禁止扩大范围。
- **验收**。在基带返回成功之后丢弃 HTTP 响应，仍只有一次发送或拨号。界面能区分等待、成功、失败与结果未知。

### 3. 关闭蜂窝数据和飞行模式需要统一约束

**复现**。关闭数据再切换制式，[制式设置](../stickd/internal/agent/controller.go#L347)在 `UserDisabledData=true` 时仍请求拉起数据连接。并发开关触发 [controller.go 第 486 行](../stickd/internal/agent/controller.go#L486)写写竞争。让底层命令全失败，关数据、开飞行模式依旧返回成功。

**源码判断**。Mac 的[飞行模式](../MySticks/Sources/MySticks/Services/StickStore.swift#L558)直走 ADB，未通知控制器。[冷启动恢复](../stickd/internal/agent/watchdog.go#L110)仅检查飞行标记，读 UIM 状态出错也被当作未初始化的证据，最后主动拨号。只有部分重连分支检查了手动关数据。[状态采集](../stickd/internal/agent/collector.go#L319)又把“已连接且有 IP”当作数据开关，临时掉线与主动关闭在前端难以区分。

- 持久化“允许蜂窝数据”“飞行模式”“漫游策略”，独立报告基带、注册、承载、IP 及最近失败原因。每棒一个串行执行队列，用户操作、定时恢复和开机服务遵循同一份策略。长操作完成前重新检查策略版本。
- 保留关数据时的短信能力。把 SIM 恢复与建立数据连接拆开。查询失败先标记未知并退避，确认异常后才做破坏性较大的恢复。同步检查 NetworkManager 的自动连接策略以及未入库的开机脚本。
- **验收**。关闭数据后依次换制式、模拟来电回落、重启服务、冷启动，主动拨号次数均为零。重新允许后才恢复拨号。命令失败明确反馈，并发用例通过竞态检测。

### 4. 先确认对象，再允许写入

| 发现 | 建议及验收 |
|---|---|
| **Swift 模拟复现**。从实机状态进入演示，调用[概览清零](../MySticks/Sources/MySticks/Views/OverviewView.swift#L272)及[保存隧道配置](../MySticks/Sources/MySticks/Views/ModesNetworkView.swift#L164)，两者都到达 HTTP 写入层。[演示数据](../MySticks/Sources/MySticks/Services/StickStore.swift#L1403)仍复用设备对象，[动作入口](../MySticks/Sources/MySticks/Services/StickStore.swift#L1334)没有统一拦截。 | 演示使用独立内存设备及模拟传输。进入演示即撤销旧会话，丢弃旧请求返回。遍历所有演示操作，真实 HTTP 和 ADB 写请求均为零。 |
| **源码判断**。[设备发现](../MySticks/Sources/MySticks/Services/ADBStickBridge.swift#L120)接收所有状态为 device 的 ADB 目标。列表按主机标签合并，[接入自动部署](../MySticks/Sources/MySticks/Services/StickStore.swift#L275)默认打开。板号参与同步去重，但还没有先确认机型和配对身份。[读取状态](../MySticks/Sources/MySticks/Services/StickHTTPClient.swift#L321)的标签校验也没有覆盖[重设转发后的写入](../MySticks/Sources/MySticks/Services/StickStore.swift#L765)。 | 未识别的设备只读。已配对设备用稳定 ID 绑定会话，标签只展示。重连、换端口或身份冲突时重新确认。接入普通 Android、两只同名棒、交换转发顺序均不自动写错设备。 |
| **Swift 模拟复现**。对 1917、1679 分别生成 NCM 切换脚本，得到相同的设备与主机 MAC，均未设置 `os_desc/use`。[高级菜单](../MySticks/Sources/MySticks/Views/ModesNetworkView.swift#L740)经 [Store](../MySticks/Sources/MySticks/Services/StickStore.swift#L487)走[旧 ADB 实现](../MySticks/Sources/MySticks/Services/ADBStickBridge.swift#L670)，绕开[已修复的 Go 路径](../stickd/internal/agent/controller.go#L241)。 | 仅保留一份协议切换逻辑。普通工作模式继续避免重枚举。高级菜单暂时隐藏已知可能卡死的“仅 ADB”。双棒分别切协议、睡眠唤醒、重插后验证 MAC 唯一、ADB 可恢复。 |

### 5. 卸载、升级与备份的保护范围

- **源码判断**。[卸载服务按钮](../MySticks/Sources/MySticks/Views/LabDiagnosticsView.swift#L531)直接调用[整目录删除](../stickd/deploy/install-update.sh#L11)。范围包括归档、流量、PIN、Webhook、WireGuard 配置及同目录下的自定义脚本。目录外的 DNS 配置等仍可能保留。自动同步开启且本次会话未记过该同步键时，后续轮询还可能重新安装。建议默认仅卸服务，持久化停用意图，另设列明范围、允许先导出并需确认的清除数据入口。
- **Swift 模拟复现**。四个文件各 1 字节、无校验清单，[备份检查](../MySticks/Sources/MySticks/Services/ModemBackupVault.swift#L27)仍返回已备份。当前对拉回的数据计算本机摘要，没有与棒端源文件摘要、预期长度核对，也没有证明写入已静止。建议使用分代目录，验证完整后才切换最新版本。中途拔线不得覆盖上一份好备份。未确认一致性前称为“在线分区备份”。
- **源码判断**。[更新脚本](../stickd/deploy/install-update.sh#L58)有二进制、清单备份和健康检查，未覆盖旧 systemd 单元、每个中断点与回滚后的再次探活。先测升级中断、坏包、服务拉不起来、设备侧脚本缺失，再把第二只棒的一键初始化纳入安装器。

### 6. 共享热点与加入外部 Wi-Fi 要区分信任范围

[来源检查](../stickd/internal/agent/watchdog.go#L289)跟随无线接口当前网段，[PIN 规则](../stickd/internal/agent/auth.go#L101)按预设地址范围判断。两处对 STA、热点和 USB 的角色定义不一致。建议第一版默认关闭 STA 侧管理，USB 即插即用保留在明确识别的直连场景，热点管理使用加密会话、失败限速和按操作授权。所有外部导入的隧道配置仅允许经过校验的网络参数，生命周期脚本由服务端生成。参考 [OWASP REST 安全指南](https://cheatsheetseries.owasp.org/cheatsheets/REST_Security_Cheat_Sheet.html)及 [Debian wg-quick 说明](https://manpages.debian.org/bookworm/wireguard-tools/wg-quick.8.en.html)。

[已读记录](../MySticks/Sources/MySticks/Services/StickStore.swift#L1154)持久化的[消息键](../MySticks/Sources/MySticks/Services/StickStore.swift#L1448)含号码、时间和整段正文。删除归档后，这份正文仍可能留在偏好中。[应用日志](../MySticks/Sources/MySticks/Services/AppLogger.swift#L25)也会保存包含号码的动作描述。建议迁移成不含正文的随机消息 ID，清理旧偏好，只记录动作类别、匿名设备标识和结果，推送预览默认隐藏验证码。

## 二、重新设计出行体验

### 第一项新功能，做一张“实际路径”卡片

当前存在两次独立选择。第一步由 Mac 决定哪些流量送去棒子，第二步由棒子决定哪些流量送进 WireGuard。下表是常用组合的**预期 IPv4 行为**，假设已收到路由、没有更高优先级的冲突路由、棒子以 4G 为上行。

| Mac 的 USB 路由 | 棒子出口 | Mac 访问公网 | Mac 访问家庭地址 |
|---|---|---|---|
| 仅内网分流 | 仅内网回家 | 酒店 Wi-Fi | USB → 4G → 家 |
| 仅内网分流 | 全局回家 | 仍可走酒店 Wi-Fi | USB → 4G → 家 |
| 全部流量 | 仅内网回家 | USB → 4G 直出 | USB → 4G → 家 |
| 全部流量 | 全局回家 | USB → 4G → 家 | USB → 4G → 家 |
| 任一 | 关闭隧道 | 取决于 Mac 路由 | 不保证回家，建议明确提示或按策略阻断 |

最容易误会的是第二行。即使[棒内测速](../stickd/internal/agent/speedtest.go#L32)显示全局出口，Mac 的普通浏览器流量也可能根本没进棒子。**所有“已生效”提示都应能回答由谁验证、何时验证。**

建议菜单栏常驻一行摘要，展开后看四项独立结果。以下为示例，并非本次实测。

> 公网走酒店 Wi-Fi，家庭 NAS 经 1917 可达。家庭域名解析失败。
>
> Mac 默认出口 · Wi-Fi ｜ 棒端上行 · 4G ｜ 家庭 IP · 可达 ｜ 家庭 DNS · 未通过
>
> 最近一次变更为 Wi-Fi 恢复后自动切回分流。可撤销。

- Mac 只读检查公网目标、家庭目标和管理地址各自的实际路由，配合系统解析器查询及一个用户选定的家庭服务。棒端独立上报承载、隧道和 DNS。两端结果不能互相代替。IPv6 未验证时明确标注覆盖范围。
- [分流模式](../stickd/internal/agent/collector.go#L709)抑制 USB 默认 DNS，同时给棒上 dnsmasq 写条件转发。只有查询到达棒子才会用到该规则。分别验收指定棒端 DNS 和 Mac 系统默认解析。后者失败时保留“免系统配置”路径并说明限制。[dnsmasq 手册](https://thekelleys.org.uk/dnsmasq/docs/dnsmasq-man.html)
- [Wi-Fi 监听](../MySticks/Sources/MySticks/Services/MacNetworkAndNotify.swift#L7)目前只依据路径可用状态触发变化。[Apple 对 satisfied 的定义](https://developer.apple.com/documentation/network/nwpath/status-swift.enum/satisfied)涉及连接和数据传输能力。酒店认证页、已关联但出口中断、已有有线网络均应独立处理。在开启自动模式、插棒、换主棒和唤醒时重新评估，探测须限定目标接口，避免把 4G 的成功误判为酒店网络恢复。
- 给自动接管加流量上限、漫游限制、连续失败门槛、恢复等待和临时暂停。自动切换前保存用户原配置，恢复时只撤销本次自动变更，保留期间的手动选择。

### 第二项新功能，按故障层级恢复

[当前全局模式](../stickd/internal/agent/watchdog.go#L205)下的公网探测没有固定蜂窝出口。家庭网络或隧道故障也可能使探测失败，随后发生重拨、断开甚至重启 ModemManager。这样可能同时影响原本可用的短信和蜂窝网络。

| 观测证据 | 优先动作 | 明确避免 |
|---|---|---|
| 手动关数据，或处于飞行模式 | 说明暂停原因，遵守当前策略 | 自动拨号 |
| 棒子正常，Mac 到家庭地址的路由错误 | 检查租约、冲突网段、实际选用的接口 | 重启基带 |
| 家庭 IP 正常，系统域名失败 | 检查 Mac 解析器与棒端转发 | 重建隧道 |
| 独立验证蜂窝直出正常，家庭目标连续失败 | 核查目标 peer、收发增量、握手与独立 DNS，再按需刷新 Endpoint | 仅凭握手年龄重启无线服务 |
| 已注册、无承载、策略允许 | 在冷却期外重拨并复查 IP | 每 30 秒无限重试 |
| SIM 存在且多次明确报告初始化卡住 | 避开切卡、通话、升级窗口，限次恢复并记录结果 | 以一次查询超时判定卡死 |

**修正原报告的三分钟规则**。WireGuard 默认在空闲时减少收发。握手年龄适合作为复查信号，先对家庭目标发起一次轻量探测，再检查收包和握手。仅在有需求且失败时重新解析域名，使用不依赖故障隧道的解析路径。刷新后仍失败，按预先选择的策略“保持阻断”或“允许直出并通知”。参考 [WireGuard 官方说明](https://www.wireguard.com/quickstart/)与[上游 DDNS 示例](https://github.com/WireGuard/wireguard-tools/blob/master/contrib/reresolve-dns/reresolve-dns.sh)。

落地前有四处实现需要一起修正。

1. **复现**。[WireGuardState](../stickd/internal/agent/system.go#L414)把任意 WG 接口视作在线。只有其他接口也会显示活动。应按目标接口与 peer 分开记录已配置、已启用、近期可达。
2. **复现**。两组 peer 经过[脱敏再合并](../stickd/internal/agent/system.go#L145)，两个预共享密钥都变成了后一组的值。[出口往返切换](../stickd/internal/agent/system.go#L207)还丢失了第一组网段。短期对多 peer 只读并完整保留原文，后续按公钥精确编辑。
3. **源码判断**。[切换出口](../stickd/internal/agent/system.go#L314)先覆盖配置，再用同一路径停旧隧道。失败时没有恢复全套旧配置，DNS 处理还会要求启动 USB，可能改变“仅热点”状态。[上游 wg-quick](https://github.com/WireGuard/wireguard-tools/blob/master/src/wg-quick/linux.bash)在停用时重新读取文件，部分场景也会自行清理策略规则。建议暂存新配置，以旧配置停旧实例，验证路由、DNS 和管理通道后提交，失败恢复原状态。是否残留规则需真机验证。
4. **源码判断**。[独立供电守护](../stickd/internal/agent/watchdog.go#L47)在热点已开时直接返回，首次 SNTP 早于蜂窝就绪且失败后可能再无重试。它也会把已连接的 STA 切回热点。将对时改为独立任务，供电判断加入持续时间，尊重用户对 STA 的选择。时钟可信前暂缓月度结算。

## 三、让状态可信，减少常驻开销

### 按 SIM 做流量账本，再做自动限额

[采集器](../stickd/internal/agent/collector.go#L180)在 QMI 不可用时改取 USB 和 Wi-Fi 合计值，[统计器](../stickd/internal/agent/sms_store.go#L359)却把两种来源当作同一计数器。读数下降就当承载重置。客户端刷新和守护进程又都会触发记账。

| 离线输入 | 当前结果 | 应满足的条件 |
|---|---|---|
| 同一承载，QMI 1000 → 局域网估计 200 → QMI 1100 | 累积 2100 | 蜂窝累计 1100，估算值仅用于临时展示 |
| 读数 1000 后清零，重启服务，读数仍为 1000 | 旧的 1000 又回来了 | 无新增流量，保持 0 |
| 无可靠时钟时启动，与存档月份不符 | [加载逻辑](../stickd/internal/agent/sms_store.go#L266)直接重置月计数，属于源码风险 | 先保留原账本，对时后再分配待结算样本 |

建议以匿名 SIM 标识、账期、启动或承载会话、数据来源及单调采样序号保存基线。单一采样任务负责入账，拒收过期样本。清零记录新的基准点，区分历史、账期和本次会话。跨 SIM、更换日期、掉电及采样乱序通过回归后，再提供漫游预算、套餐余量和预计用尽日。在此之前只做提示。

### 把常规刷新改为读取现成快照

模拟已连接、可读 SIM、安装 WG、无 Tailscale、无通话、信号采集已初始化、短信 JSON 一次成功。对同一采集器第二次调用计数。

| 在线短信数 | 0 | 15 | 40 |
|---|---:|---:|---:|
| 单次 Collect 的 CommandRunner 调用数 | 21 | 36 | 61 |

这解释了为什么仅加 2 秒缓存仍可能有明显卡顿。数值是[命令调用次数](../stickd/internal/agent/collector.go#L517)，不代表成功启动的进程数或实机用时。[Mac 探测](../MySticks/Sources/MySticks/Services/ADBStickBridge.swift#L429)即使有 agent 仍查询最多 20 条短信，之后[HTTP 刷新](../MySticks/Sources/MySticks/Services/StickStore.swift#L785)又取 PIN、Webhook、WG 配置和完整归档。独立归档任务与蜂窝守护也会读短信。

1. **短期**。合并并发读取，限制命令时间，每棒只允许一轮刷新，按连接代次丢弃过时响应。启动、重连及升级时核对磁盘摘要，其他时间做轻量发现。配置进入页面才取，普通状态不带短信正文和长期凭据。
2. **下一步**。棒端定时采集并发布不可变摘要，带采样时间、序号和各字段状态。短信按增量游标读取，来电独立更新。静态系统信息按启动缓存，SIM 相关信息切卡或基带重启即失效。保留 ADB 安装与恢复能力，兼容旧版本客户端。
3. **建议验收目标**。Mac 与两个 Web 同开十分钟，增加读者不增加采集轮数，40 条存量短信不增加普通状态子进程数。记录响应 P95、样本年龄、来电延迟、内存峰值与功耗。先测两棒基线，再定时延承诺。

### 短信功能优先做可靠投递和检索

- **复现**。模拟 Bark、JSON 返回 HTTP 503，[发送函数](../stickd/internal/agent/sms_store.go#L187)均返回成功。建议只把确认成功的请求标成已送达，失败保留有期限的待投递记录，支持退避、去重和脱敏。验证码过期后不补推。
- **复现及源码判断**。按 1 到 21 顺序追加，照 [Web 端取前 20 条](../stickd/internal/agent/web/index.html#L282)的逻辑只能看到 1 到 20，最新一条缺席。应明确按时间和稳定序号倒序分页，支持按棒、SIM、发件人及关键词搜索。已读状态与通知游标分开，首次接入不批量通知历史短信。

## 四、我会这样安排版本

| 阶段 | 用户可感知的交付 | 通过条件 |
|---|---|---|
| 首个修复版 | 短信保全、写入防重、演示隔离、关数据生效、卸载保留数据、明确设备身份及管理权限 | 上述丢失、重复、误操作用例通过。双棒和非目标设备混接时写入目标唯一 |
| 第二版 | 实际路径卡片、分层恢复、配置试运行并自动回退、流量账本、轻量快照 | 模拟家庭断网、DDNS 变化、DNS 故障、Mac 唤醒、充电宝冷启动，恢复动作与故障层匹配 |
| 第三版 | 出行预设、短信检索和投递记录、一键初始化第二只棒、双棒主备 | 每个预设先预览变更，自动接管可撤销。备用棒准备好后再切换，避免反复切换。明确现有连接可能需要重建 |

最值得做的三个预设是 **酒店办公**（默认 Wi-Fi，家庭网段走棒子）、**移动办公**（4G 接管，按预算和漫游策略执行）、**独立收信**（低频采样、短信归档、可选推送，关闭数据时明确显示推送等待联网）。三者共用一套状态和恢复逻辑。

### 四个可以单独交付的功能

1. **出发前自检**。拔掉 Mac 前，一次检查卡状态、漫游策略、剩余预算、时间同步、热点可用性、管理配对与回家服务。结果区分可离线用、必须联网和未验证。若热点与 STA 互斥，先提示影响，不为自检强制切换。
2. **试用新配置 90 秒**。改 USB 网段、切 Wi-Fi 角色或改隧道前保存已验证的上一版。棒端独立倒计时，确认新管理路径可用后提交，超时或进程重启按记录回退。先用于可逆的网络配置，排除短信、SIM 写入等一次性操作。90 秒是建议初值。
3. **酒店摆位助手**。用户依次在窗边、书桌采样，按小区、频段分组比较 SINR 中位数、RSRQ 波动和家庭服务丢包。默认只用被动采样，主动测试先显示流量预算。排除[由信号百分比推算的读数](../MySticks/Sources/MySticks/Services/StickStore.swift#L343)，样本不足时不排名。
4. **断网时间线**。菜单栏保留最近几次网络变化，展示触发原因、动作、耗时、结果和撤销入口。仅持久化脱敏后的状态变化，限制条数与总大小，兼顾 eMMC 寿命和隔夜排障。

第二只棒先验证主备接管。负载均衡、语音内核、eSIM 写卡及仅作展示的出口归属地可以后排。

## 五、原报告建议更新的口径

- 将“1917 实测”“1679 实测”“只验证接口”“异常路径待测”分栏，关联提交、固件及场景。当前设备观测足以把双向语音列为暂不支持，无法单凭报告推断所有固件的能力。
- [构建脚本](../MySticks/Scripts/build-app.sh)尝试 ad-hoc 签名并忽略失败，尚未接入 Developer ID 和公证。[忽略规则](../MySticks/.gitignore)已覆盖 `Resources/agent/`，PNG 图标仍被跟踪。SDK 回退按工具链目录条件选择。
- [SOCKS5 菜单](../MySticks/Sources/MySticks/Services/StickStore.swift#L572)实际走 [ADB 下发的 Python 服务](../MySticks/Sources/MySticks/Services/ADBStickBridge.swift#L820)，与棒内 Go 服务分开。建议统一服务状态并为双棒分配不同本地端口。
- [旧路线图](../MySticks/ROADMAP.md)中的 HTTP 优先、按 SIM 记账和确认落盘后清槽应重新打开。当前 `wg-home-autostart.sh` 未入库，换棒前需要核对实机版本，避免和 Go 守护重复控制。
