package agent

import (
	"strings"
)

// SplitNMCLITerse splits `nmcli -c no -t` lines while unescaping `\:` and `\\`.
func SplitNMCLITerse(line string, expectedFields int) []string {
	var fields []string
	var cur strings.Builder
	escaping := false
	for _, r := range line {
		if escaping {
			cur.WriteRune(r)
			escaping = false
		} else if r == '\\' {
			escaping = true
		} else if r == ':' && len(fields) < expectedFields-1 {
			fields = append(fields, cur.String())
			cur.Reset()
		} else {
			cur.WriteRune(r)
		}
	}
	if escaping {
		cur.WriteRune('\\')
	}
	fields = append(fields, cur.String())
	return fields
}

func ParseOption121Config(conf string) ([]string, string) {
	subnets := []string{}
	mode := "full"
	for _, raw := range nonEmptyLines(conf) {
		if strings.HasPrefix(raw, "# standby=") {
			mode = "reserve"
			for _, n := range strings.Split(strings.TrimPrefix(raw, "# standby="), ",") {
				if n != "" {
					subnets = append(subnets, n)
				}
			}
			continue
		}
		if strings.HasPrefix(raw, "#") {
			continue
		}
		if raw == "dhcp-option=usb0,3" && mode != "reserve" {
			mode = "split"
		}
		if strings.HasPrefix(raw, "dhcp-option=") && strings.Contains(raw, ",121,") {
			idx := strings.Index(raw, ",121,")
			tokens := strings.Split(raw[idx+5:], ",")
			for i := 0; i+1 < len(tokens); i += 2 {
				cidr := strings.TrimSpace(tokens[i])
				if cidr != "" && cidr != "0.0.0.0/0" && strings.Contains(cidr, "/") {
					subnets = append(subnets, cidr)
				}
			}
		}
	}
	return subnets, mode
}

func BuildOption121Config(subnets []string, mode string) string {
	return BuildOption121AndDNSConfigWithGateway(subnets, mode, "", nil, "192.168.68.1")
}

func BuildOption121AndDNSConfig(subnets []string, mode, homeDNS string, domains []string) string {
	return BuildOption121AndDNSConfigWithGateway(subnets, mode, homeDNS, domains, "192.168.68.1")
}

func BuildOption121AndDNSConfigWithGateway(subnets []string, mode, homeDNS string, domains []string, gatewayIP string) string {
	gw := strings.TrimSpace(gatewayIP)
	if gw == "" || gw == "—" {
		gw = "192.168.68.1"
	}
	var cleaned []string
	for _, s := range subnets {
		s = strings.TrimSpace(s)
		if s != "" && strings.Contains(s, "/") && s != "0.0.0.0/0" {
			cleaned = append(cleaned, s)
		}
	}
	var pairs []string
	for _, s := range cleaned {
		pairs = append(pairs, s+","+gw)
	}

	var lines []string
	if mode == "reserve" {
		lines = append(lines, "# standby="+strings.Join(cleaned, ","), "dhcp-option=usb0,3", "dhcp-option=usb0,6")
	} else if mode == "split" {
		lines = append(lines,
			"# Managed by stickd (Stick-Side Split-Routing: Home Only, No Default Gateway)",
			"dhcp-option=usb0,3",
			"dhcp-option=usb0,6",
		)
		if len(pairs) > 0 {
			lines = append(lines, "dhcp-option=usb0,121,"+strings.Join(pairs, ","))
		}
	} else if len(pairs) > 0 {
		lines = append(lines,
			"# Managed by stickd (Stick-Side Full 4G + Home)",
			"dhcp-option=usb0,121,"+strings.Join(pairs, ",")+",0.0.0.0/0,"+gw,
		)
	}

	dnsSrv := strings.TrimSpace(homeDNS)
	if dnsSrv != "" {
		for _, dom := range domains {
			dom = strings.Trim(strings.TrimSpace(dom), "/.")
			if dom != "" {
				lines = append(lines, "server=/"+dom+"/"+dnsSrv)
			}
		}
	}

	if len(lines) == 0 {
		return ""
	}
	return strings.Join(lines, "\n") + "\n"
}

func ParseSplitDNSConfig(conf string) (string, []string) {
	dnsSrv := ""
	domains := []string{}
	for _, raw := range nonEmptyLines(conf) {
		if !strings.HasPrefix(raw, "server=/") {
			continue
		}
		rest := strings.TrimPrefix(raw, "server=/")
		parts := strings.SplitN(rest, "/", 2)
		if len(parts) == 2 && parts[0] != "" && parts[1] != "" {
			domains = append(domains, parts[0])
			if dnsSrv == "" {
				dnsSrv = parts[1]
			}
		}
	}
	return dnsSrv, domains
}
