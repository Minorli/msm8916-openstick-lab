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
	ChangedHotspot                                       bool
	HotspotAddress                                       string
	WG, Routes, DNS                                      []byte
	Active, USB                                          bool
	WLAN, Mode, Standalone, Address                      string
	ChangedWG, ChangedRoute, ChangedWiFi, ChangedAddress bool
}
type TrialManager struct {
	path      string
	duration  time.Duration
	state     *previousNetwork // serialized by Controller.ops
	editToken string           // scoped to the initiating UI, never persisted
	deadline  atomic.Int64
	timer     *time.Timer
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
	status, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-t", "-f", "DEVICE,STATE", "dev", "status")
	if err != nil {
		return fmt.Errorf("无法保存 USB 状态")
	}
	x.USB = strings.Contains(status, "usb0:connected")
	raw, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "-g", "GENERAL.CON-UUID", "device", "show", "wlan0")
	if err != nil && (x.ChangedWiFi || x.ChangedWG) {
		return fmt.Errorf("无法确认无线状态")
	}
	x.WLAN = strings.TrimSpace(raw)
	if x.ChangedHotspot {
		if x.WLAN == "" || x.WLAN == "--" {
			return fmt.Errorf("请先开启热点")
		}
		ap, err := sharedHotspot(ctx, c.Runner, x.WLAN)
		if err != nil || !ap {
			return fmt.Errorf("仅可调整正在共享的热点")
		}
		addr, err := c.Runner.Run(ctx, "nmcli", "-g", "ipv4.addresses", "con", "show", "uuid", x.WLAN)
		if err != nil {
			return fmt.Errorf("无法保存热点旧网段")
		}
		x.HotspotAddress = strings.TrimSpace(addr)
	}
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
		// Restore the cable before taking away the recovery hotspot.
		reloadUSB := x.ChangedAddress || x.ChangedRoute || x.ChangedWG
		if x.USB && (reloadUSB || x.ChangedWiFi) {
			var usbErr error
			if x.ChangedRoute {
				if _, statErr := os.Stat("/sys/kernel/config/usb_gadget/g1/UDC"); statErr == nil && c.usbActive(ctx) {
					// Symmetric with ApplyHomeRoutes: full UDC soft replug forces macOS & Clash/VPN TUN
					// to immediately rebind back to the restored route (e.g. split -> full rollback).
					usbErr = c.SoftReplugUSB(ctx)
				} else {
					usbErr = c.activateUSB(ctx, reloadUSB)
				}
			} else {
				usbErr = c.activateUSB(ctx, reloadUSB)
			}
			if usbErr != nil {
				t.deadline.Store(1)
				c.timeline.add("USB 未恢复，保留当前无线连接，等待重试")
				return errors.Join(append(errs, usbErr)...)
			}
		}
		if x.ChangedHotspot {
			run("nmcli", "con", "modify", "uuid", x.WLAN, "ipv4.addresses", x.HotspotAddress)
		}
		if x.ChangedWiFi {
			if x.WLAN != "" && x.WLAN != "--" {
				run("nmcli", "con", "up", "uuid", x.WLAN)
			} else {
				errs = append(errs, c.SetHotspotEnabled(ctx, false))
			}
			if !x.USB && c.usbActive(ctx) && errors.Join(errs...) == nil {
				run("nmcli", "con", "down", "usb")
			}
		} else if x.ChangedWG {
			errs = append(errs, c.reloadSharedDNS(ctx, false))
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
	t.editToken = ""
	t.state = nil
	t.deadline.Store(0)
	return nil
}

type NetworkPlan struct {
	HotspotGateway string `json:"hotspot_gateway"`
	Route          string `json:"route"`
	Work           string `json:"work"`
	WG             string `json:"wg"`
	Standalone     string `json:"standalone"`
	Gateway        string `json:"gateway"`
	SSID           string `json:"ssid"`
	Password       string `json:"password"`
}

func (c *Controller) applyPlan(ctx context.Context, p NetworkPlan) error {
	if p.HotspotGateway != "" {
		if c.trial.state == nil || !c.trial.state.ChangedHotspot {
			return fmt.Errorf("请先保存热点配置")
		}
		uuid := c.trial.state.WLAN
		if _, err := c.Runner.Run(ctx, "nmcli", "con", "modify", "uuid", uuid, "ipv4.addresses", p.HotspotGateway); err != nil {
			return err
		}
		_, err := c.Runner.Run(ctx, "nmcli", "con", "up", "uuid", uuid, "ifname", "wlan0")
		return err
	}
	if p.Gateway != "" {
		raw, _ := os.ReadFile(Option121ConfPath)
		_, mode := ParseOption121Config(string(raw))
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

func (p NetworkPlan) editable() bool {
	return (p.Work != "" || p.WG != "") && p == (NetworkPlan{Work: p.Work, WG: p.WG})
}

// Extend the original undo record before touching another subsystem. The timer
// holds the original pointer, so update it in place without moving the deadline.
func (c *Controller) adjustTrial(token string, change previousNetwork, apply func() error) error {
	t := &c.trial
	if t.state == nil || token == "" || token != t.editToken || t.until() <= time.Now().Unix() {
		return fmt.Errorf("请先确认或回退原网络试用")
	}
	next := *t.state
	next.ChangedWiFi = next.ChangedWiFi || change.ChangedWiFi
	next.ChangedWG = next.ChangedWG || change.ChangedWG
	if err := persistJSON(t.file(), next); err != nil {
		return err
	}
	*t.state = next
	if err := apply(); err != nil {
		return errors.Join(err, t.finish(c, false))
	}
	c.timeline.add("已调整本次试用，原倒计时不变")
	return nil
}

func (s *Server) handleTrial(w http.ResponseWriter, r *http.Request) {
	c := s.Controller
	var req struct {
		NetworkPlan
		Action    string `json:"action"`
		EditToken string `json:"edit_token"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, 400, "无效请求")
		return
	}
	var err error
	switch req.Action {
	case "confirm", "rollback":
		err = c.trial.finish(c, req.Action == "confirm")
	case "start", "adjust":
		p := req.NetworkPlan
		if p.HotspotGateway != "" && (!isLoopback(r) || p != (NetworkPlan{HotspotGateway: p.HotspotGateway})) {
			writeError(w, 403, "请使用已连接的 Mac 单独试用热点网段")
			return
		}
		if p == (NetworkPlan{}) || (p.SSID != "" && p.Work != "") {
			writeError(w, 400, "请指定一种有效的网络试用方案")
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), 65*time.Second)
		defer cancel()
		if p.HotspotGateway != "" {
			err = c.checkGateway(ctx, p.HotspotGateway, "usb")
		} else if p.Gateway != "" {
			err = c.checkGateway(ctx, p.Gateway, "WIFI")
		}
		if err != nil {
			writeError(w, 400, err.Error())
			return
		}
		x := previousNetwork{
			ChangedWG: p.WG != "", ChangedRoute: p.Route != "" || p.Gateway != "",
			ChangedWiFi:    p.Work != "" || p.SSID != "" || p.HotspotGateway != "",
			ChangedHotspot: p.HotspotGateway != "", ChangedAddress: p.Gateway != "",
		}
		apply := func() error { return c.applyPlan(ctx, p) }
		if req.Action == "adjust" {
			if !p.editable() {
				writeError(w, 400, "仅可继续调整工作模式和出口")
				return
			}
			err = c.adjustTrial(req.EditToken, x, apply)
		} else {
			err = c.tryNetwork(ctx, x, apply)
			if err == nil && p.editable() && len(req.EditToken) >= 16 && len(req.EditToken) <= 128 {
				c.trial.editToken = req.EditToken
			}
		}
	default:
		err = fmt.Errorf("未知操作")
	}
	if err != nil {
		writeError(w, 409, err.Error())
		return
	}
	writeJSON(w, 200, map[string]any{"ok": true, "until": c.trial.until()})
}
