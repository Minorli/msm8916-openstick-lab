#!/usr/bin/env python3
"""Patch decompiled mainline msm8916-thwc-ufi001c.dts (Linux 6.6/6.12+) for OpenStick + MySticks.

What it patches cleanly and dynamically (no hardcoded phandle numbers):
1. Restores factory 3-LED blink triggers on led-r (mmc0), led-g (heartbeat), led-b (phy0tx).
2. Exposes SIM MUX GPIOs (gpio0..3) as /sys/class/leds/sim:{sel,en,sel2,en2} with sim:sel default ON,
   matching stickd's SIM slot switch and eliminating any need for openstick-sim-changer sleep/reload.
3. Expands gpio-leds-default-state pins to include gpio0..3 and removes the conflicting pinctrl-0
   from remoteproc@4080000 so gpiolib/gpio-leds owns gpio0..3 without pinctrl contention.
4. Updates board model string to identify the patched OpenStick DTB.
"""
import re
import sys
from pathlib import Path


def patch_dts(src: str) -> str:
    # 1. Discover tlmm phandle from led-r's gpios property: gpios = <0x49 0x16 0x00>;
    m_tlmm = re.search(r"led-r\s*\{[^}]*gpios\s*=\s*<(0x[0-9a-fA-F]+)\s+0x16\s+0x00>;", src, re.S)
    if not m_tlmm:
        raise ValueError("Could not locate led-r gpios with gpio22 (0x16); wrong DTB?")
    tlmm_ph = m_tlmm.group(1)

    # 2. Discover sim-ctrl-default-state phandle so we only remove THAT pinctrl from remoteproc@4080000
    m_sim_ph = re.search(r"sim-ctrl-default-state\s*\{[^}]*phandle\s*=\s*<(0x[0-9a-fA-F]+)>;", src, re.S)
    sim_ph = m_sim_ph.group(1) if m_sim_ph else None

    # 3. Remove pinctrl-0 = <sim_ph>; and pinctrl-names = "default"; from remoteproc@4080000
    if sim_ph:
        def strip_mpss_sim_pinctrl(m: re.Match) -> str:
            block = m.group(0)
            block = re.sub(rf"\n\t\t\tpinctrl-0\s*=\s*<{re.escape(sim_ph)}>;", "", block)
            block = re.sub(r'\n\t\t\tpinctrl-names\s*=\s*"default";', "", block)
            return block

        new_src, n = re.subn(r"remoteproc@4080000\s*\{.*?^\t\t\};", strip_mpss_sim_pinctrl, src, count=1, flags=re.M | re.S)
        if n != 1:
            raise ValueError("Failed to patch remoteproc@4080000")
        src = new_src

    # 4. Expand gpio-leds-default-state pins to cover gpio0..3 as well as gpio20..22
    new_src, n = re.subn(
        r'(gpio-leds-default-state\s*\{[^}]*?)pins\s*=\s*"gpio20",\s*"gpio21",\s*"gpio22";',
        r'\1pins = "gpio20", "gpio21", "gpio22", "gpio2", "gpio1", "gpio0", "gpio3";',
        src,
        count=1,
        flags=re.S,
    )
    if n != 1:
        raise ValueError("Failed to update gpio-leds-default-state pins")
    src = new_src

    # 5. Patch leds block: set default-trigger + default-state="off" on led-r/g/b, and append sim-* nodes
    def patch_leds(m: re.Match) -> str:
        block = m.group(0)
        if 'label = "sim:sel";' in block:
            return block  # already patched

        # led-r: mmc0, default-state = "off"
        block = re.sub(
            r'(led-r\s*\{[^}]*?)default-state\s*=\s*"on";',
            r'\1linux,default-trigger = "mmc0";\n\t\t\tdefault-state = "off";',
            block,
            count=1,
            flags=re.S,
        )
        # led-g: heartbeat
        block = re.sub(
            r'(led-g\s*\{[^}]*?)default-state\s*=\s*"off";',
            r'\1linux,default-trigger = "heartbeat";\n\t\t\tdefault-state = "off";',
            block,
            count=1,
            flags=re.S,
        )
        # led-b: phy0tx
        block = re.sub(
            r'(led-b\s*\{[^}]*?)default-state\s*=\s*"off";',
            r'\1linux,default-trigger = "phy0tx";\n\t\t\tdefault-state = "off";',
            block,
            count=1,
            flags=re.S,
        )

        sim_nodes = f"""
\t\tsim-sel {{
\t\t\tgpios = <{tlmm_ph} 0x02 0x00>;
\t\t\tlabel = "sim:sel";
\t\t\tdefault-state = "on";
\t\t}};

\t\tsim-en {{
\t\t\tgpios = <{tlmm_ph} 0x01 0x00>;
\t\t\tlabel = "sim:en";
\t\t\tdefault-state = "off";
\t\t}};

\t\tsim-sel2 {{
\t\t\tgpios = <{tlmm_ph} 0x00 0x00>;
\t\t\tlabel = "sim:sel2";
\t\t\tdefault-state = "off";
\t\t}};

\t\tsim-en2 {{
\t\t\tgpios = <{tlmm_ph} 0x03 0x00>;
\t\t\tlabel = "sim:en2";
\t\t\tdefault-state = "off";
\t\t}};
\t}};"""
        if not block.endswith("\n\t};"):
            raise ValueError("Unexpected leds block ending")
        return block[:-3] + sim_nodes

    new_src, n = re.subn(r"^\tleds\s*\{.*?^\t\};", patch_leds, src, count=1, flags=re.M | re.S)
    if n != 1:
        raise ValueError("Failed to patch leds node")
    src = new_src

    # 6. Annotate model string cleanly
    src = re.sub(
        r'model\s*=\s*"([^"]+)";',
        r'model = "\1 (OpenStick 6.12 patched)";',
        src,
        count=1,
    )
    return src


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: patch-ufi001c-dts.py <in.dts> <out.dts>")
    src = Path(sys.argv[1]).read_text()
    patched = patch_dts(src)
    Path(sys.argv[2]).write_text(patched)
    print(f"Patched DTS written to {sys.argv[2]} ({len(patched)} bytes)")


if __name__ == "__main__":
    main()
