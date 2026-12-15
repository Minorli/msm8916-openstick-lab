# MySticks 与 stickd 1.0.0

2026-12-15 · macOS 15 及以上，Apple Silicon · OpenStick Debian arm64 · 协议版本 1

[出行助手与网络试用](ITERATION_0.8.md)中的六种出行预设、路由诊断、独立收信、摆位对比、主备策略、网络时间线和加密归档继续适用。1.0.0 重点解决应用更新失败及版本状态不可信的问题。

## 实际故障

15:52 的两次更新日志都记录了相同的校验失败。请求携带的是 0.5.0 清单的摘要 `14defe80495f`，传输的二进制实际属于 0.8.0，摘要为 `7f8469bb58de`。棒端拒绝替换，原服务继续运行。

旧客户端在启动时保存清单，点更新时才从应用目录读程序和脚本。重建应用后，如果旧进程仍在，就可能混用两代文件。回归测试模拟了这一过程。

## 现在如何更新

1. [构建脚本](../MySticks/Scripts/build-app.sh)从内置清单确定应用版本。检查程序、脚本、Info.plist 和本地签名后才替换旧应用目录。
2. [Mac 客户端](../MySticks/Sources/MySticks/Services/AgentSyncManager.swift)重新核对启动时的清单、当前清单、应用版本、架构、协议和两项 SHA-256。只传输这次核验过的文件。每次操作使用独立目录。应用已被替换时提示退出并重新打开，阻止把新文件配上旧摘要。
3. [棒端安装器](../stickd/deploy/install-update.sh)核对脚本和程序的组合摘要、程序自报版本、协议及已有版本，拒绝降级。健康检查失败时恢复先前的程序、清单与 systemd 单元并再次探活。
4. [应用更新流程](../MySticks/Sources/MySticks/Services/StickStore.swift)复查设备身份、安装清单、磁盘程序、运行中服务和 HTTP 状态。全部一致才显示已核验。已是当前版本时，点「重新核验」只检查状态。侧栏显示应用版本及棒端状态，服务管理页对照两端同一类程序摘要。

## 1917 实机验收

| 检查 | 结果 |
| --- | --- |
| 应用自动更新 | 16:01:50 启动 MySticks 1.0.0，16:01:53 开始从 0.8.0 升级，16:02:09 应用记录核验通过 |
| 运行实例 | Mac 进程映射的可执行文件与 `dist/MySticks.app` 相同，保持连接到本机 17917 |
| 棒端程序 | 应用内嵌、棒端磁盘、进程可执行文件和接口报告的 SHA-256 均为 `0c87177a1a11943ea50a3d739ad8a4c5a3cd516a8e6b8d3b2bc27222c947185e` |
| 配置和记录 | 升级前备份校验通过。加密短信、密钥、服务配置和隧道配置逐字节一致，月流量未清零 |
| 网络 | 蜂窝和家庭探测均通过，热点和分流保持在线。Mac 默认接口 en0，公网目标 1.1.1.1 经 utun8，家庭目标和 USB 管理地址经 en7 |
| 回归 | 37 项 Go 测试、9 项 Swift 测试及 6 项安装器模拟测试通过，含一次应用包对 1917 的只读比对。Go 竞态检测和 vet 通过 |

## 本地复测

```sh
(cd stickd && go test -race -count=1 ./... && go vet ./...)
python3 stickd/deploy/test_installer.py
sh MySticks/Scripts/test-app.sh
sh MySticks/Scripts/build-app.sh release
MYSTICKS_TEST_SERIAL=openstick-1917 MYSTICKS_TEST_APP="$PWD/MySticks/dist/MySticks.app" sh MySticks/Scripts/test-app.sh
```

最后一条仅在 1917 已安装相同版本并接入时运行。实际更新由 Mac 应用执行。若本机仍运行着旧进程，先完整退出再打开新应用。仅关闭主窗口会保留菜单栏进程。

本地版本采用 ad-hoc 签名，未做 Developer ID 公证。1679 本轮未接入，双棒接管、断电中断升级和真实短信收发未作实机验收。本版本没有改写 SIM、USB 启动身份或 Mac 路由。
