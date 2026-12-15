package agent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"regexp"
	"strings"
	"sync/atomic"
	"time"
)

var domainRule = regexp.MustCompile(`^[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)*$`)

func validateRoutes(subnets []string, mode, dns string, domains []string) error {
	if mode != "full" && mode != "split" && mode != "reserve" {
		return fmt.Errorf("路由模式无效")
	}
	for _, network := range subnets {
		ip, n, e := net.ParseCIDR(network)
		if e != nil || ip.To4() == nil || n.String() != network || network == "0.0.0.0/0" {
			return fmt.Errorf("请使用规范的 IPv4 网段")
		}
	}
	if dns != "" && net.ParseIP(dns).To4() == nil {
		return fmt.Errorf("需要 IPv4 DNS 地址")
	}
	for _, d := range domains {
		if !domainRule.MatchString(strings.Trim(d, ".")) {
			return fmt.Errorf("域名无效")
		}
	}
	return nil
}

const trialFile = "/opt/mysticks/data/network-trial.json"

type previousNetwork struct {
	WG, Routes, DNS                                      []byte
	Active, USB                                          bool
	WLAN, Mode, Standalone, Address                      string
	ChangedWG, ChangedRoute, ChangedWiFi, ChangedAddress bool
}
type TrialManager struct {
	path     string
	duration time.Duration
	state    *previousNetwork // serialized by Controller.ops
	deadline atomic.Int64
	timer    *time.Timer
}

func (t *TrialManager) file() string {
	if t.path != "" {
		return t.path
	}
	return trialFile
}
func (t *TrialManager) until() int64 { return t.deadline.Load() }
func (c *Controller) usbActive(ctx context.Context) bool {
	out, _ := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE", "dev", "status")
	return strings.Contains(out, "usb0:connected")
}
func (t *TrialManager) begin(ctx context.Context, c *Controller, x previousNetwork) error {
	if t.state != nil {
		return fmt.Errorf("上次网络变更仍在等待确认")
	}
	x.Mode = c.policy().WGMode
	x.Standalone = c.policy().Standalone
	var err error
	for path, dst := range map[string]*[]byte{WireGuardConfPath: &x.WG, Option121ConfPath: &x.Routes, WGGlobalDNSConfPath: &x.DNS} {
		*dst, err = os.ReadFile(path)
		if err != nil && !os.IsNotExist(err) {
			return err
		}
	}
	_, _, x.Active = WireGuardState(ctx, c.Runner)
	x.USB = c.usbActive(ctx)
	raw, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-g", "GENERAL.CON-UUID", "device", "show", "wlan0")
	if err != nil && x.ChangedWiFi {
		return fmt.Errorf("无法确认无线状态")
	}
	x.WLAN = strings.TrimSpace(raw)
	if x.ChangedAddress {
		addr, err := c.Runner.Run(ctx, "nmcli", "-g", "ipv4.addresses", "con", "show", "usb")
		if err != nil || strings.TrimSpace(addr) == "" {
			return fmt.Errorf("无法保存 USB 旧网段")
		}
		x.Address = strings.TrimSpace(addr)
	}
	if err = persistJSON(t.file(), x); err != nil {
		return err
	}
	t.state = &x
	duration := t.duration
	if duration == 0 {
		duration = 90 * time.Second
	}
	t.deadline.Store(time.Now().Add(duration).Unix())
	t.timer = time.AfterFunc(duration, func() {
		c.ops.Lock()
		defer c.ops.Unlock()
		if t.state == &x {
			_ = t.finish(c, false)
		}
	})
	return nil
}
func (t *TrialManager) recover(c *Controller) error {
	var p *previousNetwork
	if err := readJSON(t.file(), &p); err != nil {
		return err
	}
	if p != nil {
		t.state = p
		if t.finish(c, false) != nil {
			t.deadline.Store(1)
		}
	}
	return nil
}
func restoreFile(path string, b []byte, mode os.FileMode) error {
	if b != nil {
		return writeAtomic(path, b, mode)
	}
	err := os.Remove(path)
	if os.IsNotExist(err) {
		return nil
	}
	return err
}
func (t *TrialManager) finish(c *Controller, keep bool) error {
	x := t.state
	if x == nil {
		return fmt.Errorf("没有待确认的变更")
	}
	if keep && (t.until() <= time.Now().Unix()) {
		return fmt.Errorf("试用已到期或回退未完成")
	}
	if t.timer != nil {
		t.timer.Stop()
	}
	if !keep {
		ctx, cancel := context.WithTimeout(context.Background(), 55*time.Second)
		defer cancel()
		var errs []error
		run := func(n string, args ...string) { _, e := c.Runner.Run(ctx, n, args...); errs = append(errs, e) }
		if x.ChangedWG {
			if _, _, active := WireGuardState(ctx, c.Runner); active {
				run("wg-quick", "down", WireGuardConfPath)
			}
			errs = append(errs, restoreFile(WireGuardConfPath, x.WG, 0600), restoreFile(WGGlobalDNSConfPath, x.DNS, 0644))
			if x.Active {
				run("wg-quick", "up", WireGuardConfPath)
			}
		}
		if x.ChangedRoute {
			errs = append(errs, restoreFile(Option121ConfPath, x.Routes, 0644))
		}
		if x.ChangedAddress {
			run("nmcli", "con", "modify", "usb", "ipv4.addresses", x.Address)
		}
		if x.ChangedWiFi {
			if x.WLAN != "" && x.WLAN != "--" {
				run("nmcli", "con", "up", "uuid", x.WLAN)
			} else {
				errs = append(errs, c.SetHotspotEnabled(ctx, false))
			}
		}
		if x.USB && (x.ChangedRoute || x.ChangedWG || x.ChangedAddress || (x.ChangedWiFi && !c.usbActive(ctx))) {
			run("nmcli", "con", "up", "usb")
		} else if !x.USB && x.ChangedWiFi && c.usbActive(ctx) {
			run("nmcli", "con", "down", "usb")
		}
		if cfg := c.policy(); cfg.WGMode != x.Mode || cfg.Standalone != x.Standalone {
			errs = append(errs, c.changePolicy(func(p *AgentConfig) { p.WGMode = x.Mode; p.Standalone = x.Standalone }))
		}
		if err := errors.Join(errs...); err != nil {
			c.timeline.add("网络回退未完成，请检查设备")
			t.deadline.Store(1)
			return err
		}
		c.timeline.add("已恢复上一版网络配置")
	} else {
		c.timeline.add("已确认网络配置")
	}
	if err := os.Remove(t.file()); err != nil && !os.IsNotExist(err) {
		t.deadline.Store(1)
		return err
	}
	t.state = nil
	t.deadline.Store(0)
	return nil
}

type NetworkPlan struct {
	Route      string `json:"route"`
	Work       string `json:"work"`
	WG         string `json:"wg"`
	Standalone string `json:"standalone"`
	Gateway    string `json:"gateway"`
	SSID       string `json:"ssid"`
	Password   string `json:"password"`
}

func (c *Controller) applyPlan(ctx context.Context, p NetworkPlan) error {
	if p.Gateway != "" {
		ip, n, e := net.ParseCIDR(p.Gateway)
		if e != nil || ip.To4() == nil || !ip.IsPrivate() || !strings.HasSuffix(p.Gateway, ".1/24") || n.Contains(net.ParseIP("10.42.0.1")) {
			return fmt.Errorf("USB 网关需为独立私网的 .1/24 地址")
		}
		raw, _ := os.ReadFile(Option121ConfPath)
		subnets, mode := ParseOption121Config(string(raw))
		for _, s := range subnets {
			_, home, _ := net.ParseCIDR(s)
			if home != nil && (home.Contains(ip) || n.Contains(home.IP)) {
				return fmt.Errorf("与家庭网段冲突")
			}
		}
		if _, err := c.Runner.Run(ctx, "nmcli", "con", "modify", "usb", "ipv4.addresses", p.Gateway); err != nil {
			return err
		}
		if p.Route == "" {
			p.Route = mode
		}
	}
	if p.Route != "" || p.WG != "" {
		raw, err := os.ReadFile(Option121ConfPath)
		if err != nil && !os.IsNotExist(err) {
			return err
		}
		nets, _ := ParseOption121Config(string(raw))
		dns, suffix := ParseSplitDNSConfig(string(raw))
		if p.WG != "" {
			if err = c.SetWireGuardEgressMode(ctx, p.WG, nets, dns); err != nil {
				return err
			}
		}
		if p.Route != "" {
			if p.Route == "split" && len(nets) == 0 && p.Gateway == "" {
				return fmt.Errorf("请先配置家庭网段")
			}
			if err = c.ApplyHomeRoutes(ctx, nets, p.Route, dns, suffix); err != nil {
				return err
			}
		}
	}
	if p.Standalone != "" {
		switch p.Standalone {
		case "auto", "inbox", "sta":
		default:
			return fmt.Errorf("独立模式无效")
		}
		if err := c.changePolicy(func(cfg *AgentConfig) { cfg.Standalone = p.Standalone }); err != nil {
			return err
		}
	}
	if p.SSID != "" {
		return c.ConnectWiFiSTA(ctx, p.SSID, p.Password)
	}
	if p.Work != "" {
		return c.SetWorkMode(ctx, p.Work)
	}
	return nil
}

func (c *Controller) tryNetwork(ctx context.Context, previous previousNetwork, apply func() error) error {
	if err := c.trial.begin(ctx, c, previous); err != nil {
		return err
	}
	if err := apply(); err != nil {
		return errors.Join(err, c.trial.finish(c, false))
	}
	c.timeline.add("网络试用中，90 秒内需确认")
	return nil
}

func (s *Server) handleTrial(w http.ResponseWriter, r *http.Request) {
	c := s.Controller
	var req struct {
		NetworkPlan
		Action string `json:"action"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, 400, "无效请求")
		return
	}
	var err error
	switch req.Action {
	case "confirm", "rollback":
		err = c.trial.finish(c, req.Action == "confirm")
	case "start":
		p := req.NetworkPlan
		if p == (NetworkPlan{}) || (p.SSID != "" && p.Work != "") {
			writeError(w, 400, "请指定一种有效的网络试用方案")
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), 65*time.Second)
		defer cancel()
		x := previousNetwork{ChangedWG: p.WG != "", ChangedRoute: p.Route != "" || p.Gateway != "", ChangedWiFi: p.Work != "" || p.SSID != "", ChangedAddress: p.Gateway != ""}
		err = c.tryNetwork(ctx, x, func() error { return c.applyPlan(ctx, p) })
	default:
		err = fmt.Errorf("未知操作")
	}
	if err != nil {
		writeError(w, 409, err.Error())
		return
	}
	writeJSON(w, 200, map[string]any{"ok": true, "until": c.trial.until()})
}
