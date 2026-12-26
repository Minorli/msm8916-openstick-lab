<p align="center">
  <img src="MySticks/Resources/AppIcon-1024.png" width="112" height="112" alt="MySticks App Icon" />
</p>

<p align="center">
  <b>English</b> | <a href="README_ZH.md">简体中文</a>
</p>

# MSM8916 OpenStick Lab

Turn a $8 Qualcomm Snapdragon 410 (MSM8916) 4G USB dongle running **Debian 13 (Trixie) + Linux 6.12 LTS** into an autonomous travel router, WireGuard home-network bridge, encrypted SMS gateway, and composite USB hardware lab — controlled by a native macOS SwiftUI app (**MySticks**) and an embedded mobile Web Console (**stickd**).

**Core philosophy: *"Stick owns the network; zero macOS system configuration."***  
Plug into any Mac for driverless CDC NCM tethering, zero-conflict Clash/VPN TUN coexistence, DHCP Option 121 split-routing back to your homelab, and native SMS/OTP notifications. Unplug and move to a power bank and it automatically spins up a 2.4 GHz hotspot with a PIN-protected HTTPS mobile console.

> **2026-12-27 · [v1.3.13 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.13) (Full Clash/Mihomo Travel Toolkit — Portal Assist, Selective Zombie Flush, 3-Leg Latency Attribution & Hijack Audit)**:
> - **Hotel Captive Portal Auto-Assist**: One-click suspend Clash TUN + open hotel portal login page, automatically poll `en0` (`IFSCOPE`) every 3s for up to 3 minutes, and unconditionally restore TUN the instant login succeeds (or on cancel/timeout).
> - **Selective Zombie Connection Flush (`DELETE /connections/{id}`)**: Automatically flushes stale public TCP/QUIC connections in Clash right after `Split ⇄ Full 4G` switches so apps reconnect in < 1s — strictly preserving home subnets (`172.16.0.0/24`, `10.8.0.0/24`), stick management IP, and loopback sessions.
> - **3-Leg "Who Is Slow?" Latency Attribution**: Simultaneously probes direct hotel Wi-Fi (`en0`), the active Clash proxy node (`GET /proxies/{node}/delay`), and the 4G WireGuard home tunnel (`172.16.0.1`) to pinpoint whether the bottleneck is hotel Wi-Fi, proxy node, or cellular.
> - **Precision Home-Subnet Hijack Audit**: Audits live Clash `/rules` and `/connections` to name the exact offending rule or hijacked home connection, with one-click hijacked-connection flush and copyable `route-exclude-address` / `prepend-rules` YAML snippet.
>
> **Previous Milestones**:
> - **[v1.3.12](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.12)**: Environment-aware Clash / Mihomo TUN automation (progressive disclosure, Keychain secret, loopback-only API) + compact native macOS tabbed Settings window.
> - **[v1.3.11](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.11)**: Bidirectional `SoftReplugUSB` (`full ⇄ split` + `trial rollback`), `activateUSB` carrier bounce, and default-stack HTTPS anti-blackhole shield.
> - **[v1.3.10](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.10)**: Deep thermal & power optimization — 6× fewer background wakeups (`?bg=1` on unfocused/hidden windows), true Wi-Fi radio power-down (`nmcli radio wifi off`) in USB-only mode, and Bluetooth `rfkill` soft-block (**-20.4°C PMIC / -11°C Modem** measured).
> - **[v1.3.9](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.9)**: Permanent fix for macOS Clash Verge / `mihomo` TUN blackhole on `Full 4G → Split` via `stickd`'s 1.5s software USB Gadget UDC detach/rebind (`SoftReplugUSB`) + auto-reconnecting confirm.
> - **[v1.3.8](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.8)**: Scoped Wi-Fi L3/Captive-Portal health monitor (`IFSCOPE` `--interface en0`), explicit Cause + Action failover/recovery macOS notifications, foreground notification fix, sleep/wake guard, and one-click Menu Bar route switcher.
> - **[v1.3.7](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.7)**: Full bilingual EN/ZH support across `MySticks.app`, `stickd` embedded mobile Web Console, and repo docs, plus permanent RF-EMI random reboot fix (`kernel.sysrq = 0`).
> - **[v1.3.6](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.6)**: Full per-stick preference persistence, sparse FAT32 emergency USB drive (128 MB–2 GB), `nf_tables` outbound TTL spoofing (65/64) & hotspot speed cap / MAC blocklist, single-endpoint composite USB HID Mouse + Keyboard typer, USB ACM serial console, smart baseband self-heal, whitelist SMS remote commands, zero-cellular LAN Dropzone, and 7 debounced macOS Smart Alerts.
> - **[v1.3.4](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.4)**: Root fix for Linux 6.12 `bam-dmux` autosuspend drops, PM8916 30s hardware watchdog, 6-zone thermal telemetry, exclusive physical button gestures, and fast `KillMode=process` agent upgrades.
> - **[v1.3.2](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2)**: Debian 13.8 (Trixie) + `linux-postmarketos-qcom-msm8916 6.12.1` + patched DTB images & EDL 9008 base firmware bundle (hosted permanently on `v1.3.2`).

---

## Screenshots

<table>
  <tr>
    <td align="center" width="70%">
      <img src="MySticks/Resources/screenshot-main.png" alt="MySticks Main Window · Overview" />
      <br />
      <sub><b>Native macOS Main Window</b>: 5-section sidebar, speed test &amp; real-time throughput chart, 14-day traffic bars, 6-zone SoC thermals, and quick toggles</sub>
    </td>
    <td align="center" width="30%">
      <img src="MySticks/Resources/screenshot-menubar.png" alt="MySticks Menu Bar Popover" />
      <br />
      <sub><b>Menu Bar Control Center</b>: Live link path overview, WireGuard egress, hotspot, cellular data, and airplane mode</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="70%">
      <img src="MySticks/Resources/screenshot-travel.png" alt="MySticks Travel & Pre-Trip Check" />
      <br />
      <sub><b>Travel &amp; Pre-Trip Check</b>: Real macOS route inspection + 13+4 unified stick &amp; Mac preflight checklist</sub>
    </td>
    <td align="center" width="30%">
      <img src="MySticks/Resources/screenshot-web.png" alt="stickd Mobile Web Console" />
      <br />
      <sub><b>Mobile Web Console (HTTPS :17943)</b>: Self-contained bilingual 4-tab console for standalone power-bank use</sub>
    </td>
  </tr>
</table>

---

## Architecture

```text
Mac (MySticks.app v1.3.13 · Zero macOS config · Clash/VPN TUN-friendly · Bilingual EN/ZH)
  ├── USB CDC NCM / ADB Forward ──▶ stickd v1.3.13 (:17917, static Go arm64, ~5 MB RSS)
  │     ├── Debian 13.8 (Trixie) + Linux 6.12.1 LTS
  │     │     └── 6-zone thermals · PM8916 HW watchdog · bam-dmux keepalive · kernel.sysrq=0 · button gestures
  │     ├── ModemManager 1.24 / QMI
  │     │     └── LTE band lock · Neighbor cell scanner · AES-GCM SMS archive · Bark/Webhook · SMS remote cmds · lpac eUICC
  │     ├── NetworkManager 1.52 / nftables
  │     │     └── DHCP Option 121 split-routing · Split-DNS · TCP MSS clamping · TTL spoof · Hotspot speed cap & MAC block
  │     ├── Linux USB configfs
  │     │     └── Live CDC NCM/ECM/RNDIS switch + Composite HID Mouse/Keyboard · Sparse FAT32 Drive · ACM Serial
  │     ├── GPIO SIM MUX (External Nano-SIM slot ⇄ Onboard MFF2 eSIM)
  │     ├── Built-in RFC 1928 SOCKS5 (:10808) + WireGuard (Home LAN / Global Exit) + Zero-Cellular LAN Dropzone
  │     └── Standalone Power-Bank Watchdog + Self-Contained Bilingual Web Console (HTTPS :17943 · PIN protected)
  └── Plug into Power Bank ──▶ Connect phone to hotspot → https://10.42.0.1:17943/ or ssh user@10.42.0.1
```

---

## Repository Layout

```text
msm8916-openstick-lab/
├── MySticks/          # Native macOS app (SwiftUI + AppKit + Swift Charts, Main Window + Menu Bar)
├── stickd/            # Ultra-lightweight Go daemon for the stick (linux/arm64 static binary, ~5 MB RAM)
├── tools/openstick-os/# EDL/online partition backup, USB reverse proxy, OS hardening, 6.12 DTB patch & boot.img scripts
├── docs/              # Step-by-step stock Android → Debian 13 + Linux 6.12.1 flashing guide & release notes
├── identify.sh        # Read-only hardware / modem / USB gadget probe script (compatible with legacy adbd)
├── macos.md           # macOS networking, SMS, and VoLTE/CSFB voice research notes
├── README.md          # English overview (this file)
└── README_ZH.md       # 简体中文完整文档
```

---

## Quick Start

### 1. Flash a Brand-New Stock Android Stick (Optional)
Follow the step-by-step flashing and upgrade guide in [docs/FLASH_AND_UPGRADE_GUIDE.md](docs/FLASH_AND_UPGRADE_GUIDE.md) (Chinese; commands are universal).  
EDL 9008 base images, `linux-postmarketos-qcom-msm8916 6.12.1` `.deb`, and the patched DTB are hosted permanently on [v1.3.2 Release](https://github.com/Minorli/msm8916-openstick-lab/releases/tag/v1.3.2).

### 2. Install or Build `MySticks.app` (macOS 15+, Apple Silicon)

**Option A — Prebuilt DMG:** Download `MySticks-1.3.13-macos-arm64.dmg` from [GitHub Releases](https://github.com/Minorli/msm8916-openstick-lab/releases/latest) and drag `MySticks.app` into `/Applications`.

**Option B — Build from source** (automatically runs Go tests, cross-compiles `stickd` for `linux/arm64`, embeds it into the app bundle, and installs to `/Applications/MySticks.app`):
```sh
cd MySticks
sh Scripts/build-app.sh release
open /Applications/MySticks.app
```

> **Prerequisites for source builds:** macOS 15+, Xcode / Swift Command Line Tools, Go 1.22+, and `adb` (`brew install android-platform-tools`).

### 3. Plug & Pair
Plug your OpenStick into USB and click **+ Pair USB Stick** in `MySticks.app`. The app verifies the stick's unique eMMC serial number, atomically deploys `stickd` with triple SHA-256 verification (auto-rollback on any failure), syncs the batteryless RTC clock, and puts you online immediately.

---

## Key Capabilities

| Area | Highlights |
| :--- | :--- |
| **Zero-Config Mac Tethering** | Live-switch `CDC NCM` / `CDC ECM` / `RNDIS` + `ADB` via Linux `configfs`; RFC 3442 Option 121 split-routing (`Home Only` vs `Full 4G`), Split-DNS, automatic TCP MSS clamping, and clean coexistence with Clash / VPN TUN interfaces. |
| **Auto-Failover & Travel Tools** | `NWPathMonitor`-driven automatic 4G failover when Mac Wi-Fi drops (with configurable MB safety budget), 90-second transactional network trial with auto-rollback, 13+4 pre-trip readiness check, RF desk placement comparator, and per-stick preference persistence. |
| **SMS, OTP & Voice Signaling** | Native Messages-style UI, AES-GCM encrypted archive on stick, instant OTP extraction & macOS copy notifications, Bark/JSON Webhook forwarding, SIM auto-clean, whitelist SMS remote ops (`#status`, `#wg`, `#modem`, `#ap on/off`, `#reboot`), and CSFB dialer/ring alerts. |
| **Hardware Lab & Network Guard** | Single-endpoint composite **USB HID Mouse (45s keep-awake jiggler) + Hardware Keyboard Typer**, sparse **FAT32 Emergency USB Drive** (128 MB–2 GB, RO/RW), **USB ACM Serial Console**, `nf_tables` outbound **TTL spoofing (65/64)**, **Hotspot guest speed cap & MAC blocklist**, **Zero-Cellular LAN Dropzone**, and **QMI neighbor cell scanner**. |
| **Stability & Flash Protection** | Linux 6.12 `bam-dmux` autosuspend root fix, `kernel.sysrq = 0` RF-EMI reboot immunity, PM8916 30s hardware watchdog, smart stepped baseband self-heal (max 3 deep resets/day), volatile RAM `journald` flash guard, and one-click local modem calibration backup (`fsg`/`fsc`/`modemst1`/`modemst2`). |
| **Standalone Power-Bank Mode** | Detects non-USB-host power automatically, enables 2.4 GHz WPA2 hotspot, syncs time via pure-IP SNTP, and serves a self-contained bilingual HTTPS Web Console (`:17943`, PIN-protected). |

---

## Verified Hardware

Tested on two Qualcomm MSM8916 (`soc_id 206`, quad-core Cortex-A53 @ 1 GHz, 512 MiB RAM, 8 GB eMMC, `UFI001C` / `UFI103S`-class) units (`1917` daily driver and `1679` lab unit) running **Debian 13.8 (Trixie) + `Linux 6.12.1-msm8916` LTS**:

- **Cold boot**: ~13–14s to full LTE + WireGuard + `stickd` online
- **Daemon footprint**: `stickd` ~5 MB RSS (systemd `MemoryMax=64M`), zero flash thrashing
- **USB Ethernet RTT**: ~1.3 ms over native macOS `CDC NCM`
- **Compatible boards**: `thwc-ufi001c`, `thwc-uf896`, `yiming-uz801v3`, `jz01-45-v33`, `fy-mf800` (verify PCB silkscreen, eMMC size, and DTB before flashing; always back up modem calibration partitions first)

---

## Documentation

- [中文完整文档 (Chinese README)](README_ZH.md)
- [Stock Android → Debian 13 + Linux 6.12.1 Flashing & Upgrade Guide (ZH)](docs/FLASH_AND_UPGRADE_GUIDE.md)
- [MySticks macOS Client Documentation](MySticks/README.md)
- [stickd Agent & REST API Reference](stickd/README.md)
- [OS Hardening & DTB Patch Toolkit](tools/openstick-os/README.md)
- [macOS Networking & Voice Research Notes](macos.md)

---

## Privacy & Security

Public documentation refers to test units only by generic tags (`1917`, `1679`). Serial numbers, IMEI, ICCID, IMSI, phone numbers, real SSIDs/passwords, WireGuard/SSH keys, and raw modem calibration backups (`~/Library/Application Support/MySticks/Backups/`) never enter Git.
