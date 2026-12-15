#!/bin/sh
# Read-only acceptance probe for stickd 1.0.2–1.3 on one attached OpenStick.
# It only reads state; nothing on the device changes. Plug in exactly one stick
# (the factory ADB serial is shared), then: sh stickd/Scripts/acceptance-1.3.sh > report.txt
set -u
ADB=${ADB:-$(command -v adb || echo /opt/homebrew/bin/adb)}
[ -x "$ADB" ] || { echo "adb not found; set ADB=/path/to/adb" >&2; exit 2; }
count=$("$ADB" devices | awk 'NR>1 && $2=="device"' | wc -l | tr -d ' ')
[ "$count" = "1" ] || { echo "attach exactly one stick (found $count)" >&2; exit 2; }

run() { printf '\n## %s\n$ %s\n' "$1" "$2"; "$ADB" shell "$2" 2>&1 | sed 's/\r$//'; }

echo "# stickd acceptance probe · $(date -u +%Y-%m-%dT%H:%M:%SZ)"
run "Agent version and health" 'wget -qO- http://127.0.0.1:17917/api/v1/version 2>/dev/null || curl -s http://127.0.0.1:17917/api/v1/version'
run "Pre-departure self-check (1.2)" 'wget -qO- http://127.0.0.1:17917/api/v1/preflight 2>/dev/null || curl -s http://127.0.0.1:17917/api/v1/preflight'
run "SSH root password detection (1.0.2): expect permitrootlogin and passwordauthentication lines" 'sshd -T 2>/dev/null | grep -iE "^(permitrootlogin|passwordauthentication) "'
run "Clock tool used by preflight (1.2): expect a path and yes/no" 'command -v timedatectl; timedatectl show -p NTPSynchronized --value'
run "Hotspot key management read by preflight (1.2): expect wpa-psk or empty" 'nmcli -c no -g 802-11-wireless-security.key-mgmt con show WIFI'
run "systemd hardening (1.1): expect NoNewPrivileges=yes PrivateTmp=yes ProtectHome=read-only GOMEMLIMIT" 'systemctl show mysticks-agent -p ActiveState -p NoNewPrivileges -p PrivateTmp -p ProtectHome -p MemoryMax -p Environment -p RuntimeDirectory'
run "Runtime directory for the USB switch script (1.0.2)" 'ls -ld /run/mysticks; ls -l /run/mysticks 2>/dev/null'
run "WireGuard egress and wwan0 IPv6 (1.0.2): disable_ipv6 should be 1 only in global mode" 'wg show interfaces 2>/dev/null; ip rule | grep -E "51820|fwmark" ; cat /proc/sys/net/ipv6/conf/wwan0/disable_ipv6'
run "Agent resource use (1.1 sampling): note RSS and CPU time, repeat after 10 idle minutes" 'ps -o pid,rss,etime,time,args -C stickd 2>/dev/null || ps | grep [s]tickd'
run "Process tree commands over 10 s while no client is viewing (1.1): fewer is better" 'for i in 1 2 3 4 5 6 7 8 9 10; do ps -o comm= --ppid "$(pidof stickd)" 2>/dev/null; sleep 1; done | sort | uniq -c'
echo
echo "# Done. Nothing on the device was changed."
