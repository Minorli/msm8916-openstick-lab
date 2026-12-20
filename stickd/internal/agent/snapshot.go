package agent

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

type Event struct {
	At      int64  `json:"at"`
	Message string `json:"message"`
}
type Timeline struct {
	mu      sync.Mutex
	path    string
	entries []Event
	saved   time.Time
	pending bool
}

func (t *Timeline) add(message string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	n := len(t.entries)
	if n > 0 && t.entries[n-1].Message == message {
		return
	}
	t.entries = append(t.entries, Event{time.Now().Unix(), message})
	if len(t.entries) > 60 {
		t.entries = t.entries[len(t.entries)-60:]
	}
	t.pending = true
	// State flapping must not rewrite eMMC every few seconds. flush runs on exit.
	if t.path != "" && time.Since(t.saved) >= 30*time.Second {
		t.flushLocked()
	}
}

func (t *Timeline) flush() {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.flushLocked()
}

func (t *Timeline) flushLocked() {
	if t.path == "" || !t.pending {
		return
	}
	if persistJSON(t.path, t.entries) == nil {
		t.pending = false
		t.saved = time.Now()
	}
}
func (t *Timeline) list() []Event {
	t.mu.Lock()
	defer t.mu.Unlock()
	return append([]Event{}, t.entries...)
}

type snapshotFeed struct {
	hotspotCert    *tls.Certificate
	mu             sync.RWMutex
	value          StatusSnapshot
	ready          chan struct{}
	refresh        chan struct{}
	bearerReady    chan struct{}
	cellular, home *bool
	archiveErr     string
	viewedAt       atomic.Int64
}

func (s *Server) Start(ctx context.Context) error {
	if s.SMS.loadErr != nil {
		return fmt.Errorf("短信归档无法读取，拒绝覆盖")
	}
	if s.Config.err != nil {
		return fmt.Errorf("无法加载配置")
	}
	c := s.Controller
	c.Config = s.Config
	c.timeline.path = "/opt/mysticks/data/events.json"
	_ = readJSON(c.timeline.path, &c.timeline.entries)
	if err := c.trial.recover(c); err != nil {
		return err
	}
	cfg := c.policy()
	if cfg.LEDsMuted != nil {
		_ = c.SetLEDsMuted(*cfg.LEDsMuted)
	}
	if cfg.AirplaneMode {
		_ = c.applyAirplane(ctx, true)
	} else if cfg.UserDisabledData {
		_ = c.applyData(ctx, false)
	}
	_ = c.ApplyLabNetGuard(ctx)
	f := &snapshotFeed{ready: make(chan struct{}), refresh: make(chan struct{}, 1), bearerReady: make(chan struct{}, 1)}
	s.feed = f
	go func() {
		for ctx.Err() == nil {
			// A single writer samples the hardware. Readers never initiate modem work.
			sc, cancel := context.WithTimeout(ctx, 16*time.Second)
			v := s.Collector.Collect(sc, c.Socks != nil && c.Socks.IsRunning(), s.SOCKS5Port)
			v.HIDJigglerActive = c.jiggler.isActive()
			lc := c.labConfig()
			v.TTLFixValue = lc.TTLFixValue
			v.HotspotLimitMbps = lc.HotspotLimitMbps
			v.BlockedMACs = lc.BlockedMACs
			if v.USBDriveSizeMB == 0 {
				v.USBDriveSizeMB = validUSBDriveSizeMB(lc.USBDriveSizeMB)
			}
			v.SmartHealEnabled = c.smartHealEnabled()
			v.SmartHealCount, v.LastSmartHealAt, v.LastSmartHealReason = c.smartHeal.stats()
			v.SMSCommandsEnabled = c.smsCmd.get().Enabled
			if len(lc.BlockedMACs) > 0 && len(v.WiFiClients) > 0 {
				blockedSet := map[string]bool{}
				for _, bm := range lc.BlockedMACs {
					blockedSet[strings.ToLower(bm)] = true
				}
				for i := range v.WiFiClients {
					if blockedSet[strings.ToLower(v.WiFiClients[i].MAC)] {
						v.WiFiClients[i].Blocked = true
					}
				}
			}
			if v.WGActive {
				out, _ := c.Runner.Run(sc, "wg", "show", "home", "latest-handshakes")
				v.WGHandshake = latestHandshake(out)
			}
			cancel()
			cached, _ := f.getCertificate(nil)
			pair, err := hotspotPair("/opt/mysticks/data", hotspotIP(v), cached)
			if err != nil && cached != nil {
				c.timeline.add("热点证书不可用，请检查设备存储")
			}
			v.HotspotFingerprint = fingerprint(pair)
			f.mu.Lock()
			f.hotspotCert = pair
			old := f.value
			if old.SIMKey != v.SIMKey || !v.DataEnabled || !v.DataAllowed || v.Airplane {
				f.cellular = nil
				f.home = nil
			}
			if !v.WGActive {
				f.home = nil
			}
			v.Sequence = old.Sequence + 1
			f.value = v
			if v.Sequence == 1 {
				close(f.ready)
			}
			f.mu.Unlock()
			if v.DataEnabled && (!old.DataEnabled || old.SIMKey != v.SIMKey) {
				select {
				case f.bearerReady <- struct{}{}:
				default:
				}
			}
			if old.ModemState != v.ModemState {
				c.timeline.add("蜂窝状态 · " + v.ModemState)
			}
			if old.WGEgressMode != v.WGEgressMode {
				c.timeline.add("回家出口 · " + v.WGEgressMode)
			}
			delay := sampleDelay(v, c.policy().Standalone, time.Since(f.lastViewed()))
			select {
			case <-ctx.Done():
				return
			case <-f.refresh:
			case <-time.After(delay):
			}
		}
	}()
	go func() {
		// A failed first upgrade must leave the plaintext archive readable by the old agent.
		if f, e := os.Open("/opt/mysticks/.upgrade-lock"); e == nil {
			_ = syscall.Flock(int(f.Fd()), syscall.LOCK_SH)
			_ = f.Close()
		}
		for ctx.Err() == nil {
			sc, cancel := context.WithTimeout(ctx, 20*time.Second)
			err := s.Collector.archiveOnce(sc, c, s.Config.Get(), s.SMS)
			cancel()
			if err == nil {
				s.processIncomingSMSCommands(ctx, s.SMS.List())
				err = s.SMS.deliver(ctx, s.Config.Get())
			}
			f.mu.Lock()
			f.archiveErr = ""
			if err != nil {
				f.archiveErr = "归档或清理未完成，将重试"
			}
			f.mu.Unlock()
			if err != nil {
				c.timeline.add("短信归档或清理未完成")
			}
			select {
			case <-ctx.Done():
				return
			case <-time.After(15 * time.Second):
			}
		}
	}()
	StartPowerBankWatchdog(ctx, c)
	StartHardwareButtonListener(ctx, s)
	go s.guard(ctx)
	return nil
}

// sampleDelay spends modem queries only when someone is looking. Watchdogs
// accept snapshots up to 40 s old, so the idle interval stays well below that.
func sampleDelay(v StatusSnapshot, standalone string, sinceViewed time.Duration) time.Duration {
	switch {
	case len(v.ActiveCalls) > 0:
		return time.Second
	case standalone == "inbox":
		return 20 * time.Second
	case sinceViewed > time.Minute:
		return 15 * time.Second
	case v.PowerSource == "power_bank":
		return 5 * time.Second
	}
	return 2500 * time.Millisecond
}

func (f *snapshotFeed) viewed() { f.viewedAt.Store(time.Now().UnixNano()) }
func (f *snapshotFeed) lastViewed() time.Time {
	return time.Unix(0, f.viewedAt.Load())
}

func (s *Server) kick() {
	if s.Collector != nil {
		s.Collector.invalidate()
	}
	if s.feed != nil {
		select {
		case s.feed.refresh <- struct{}{}:
		default:
		}
	}
}
func (f *snapshotFeed) get() StatusSnapshot {
	f.mu.RLock()
	defer f.mu.RUnlock()
	st := f.value
	st.HomeReachable = f.home
	st.CellularReachable = f.cellular
	st.ArchiveError = f.archiveErr
	return st
}
func latestHandshake(raw string) int64 {
	var latest int64
	for _, line := range nonEmptyLines(raw) {
		f := strings.Fields(line)
		if len(f) < 2 {
			continue
		}
		if ts, err := strconv.ParseInt(f[1], 10, 64); err == nil && ts > latest {
			latest = ts
		}
	}
	return latest
}
func homeTarget() string {
	data, _ := os.ReadFile(Option121ConfPath)
	dns, _ := ParseSplitDNSConfig(string(data))
	if ip := net.ParseIP(dns); ip != nil && ip.IsPrivate() {
		return dns
	}
	networks, _ := ParseOption121Config(string(data))
	for _, cidr := range networks {
		_, n, err := net.ParseCIDR(cidr)
		if err == nil && n.IP.IsPrivate() && n.IP.To4() != nil {
			v := n.IP.To4()
			v[3] |= 1
			return v.String()
		}
	}
	return ""
}

// nil means the probe could not run reliably. Never count tool/mark failures as outages.
func (c *Controller) probe(ctx context.Context, iface, addr string) *bool {
	if addr == "" {
		return nil
	}
	args := []string{"-I", iface, "-c", "1", "-W", "2", addr}
	if iface == "wwan0" {
		args = append([]string{"-m", strconv.Itoa(wgRoutingMark)}, args...)
	}
	out, err := c.Runner.Run(ctx, "ping", args...)
	var exit interface{ ExitCode() int }
	if ctx.Err() != nil || strings.Contains(out, "SO_MARK") || strings.Contains(strings.ToLower(out), "failed to set mark") ||
		(err != nil && (!errors.As(err, &exit) || exit.ExitCode() != 1)) {
		return nil
	}
	ok := err == nil
	return &ok
}

func (c *Controller) cellularProbe(ctx context.Context, enabled bool) *bool {
	offline := false
	if !enabled {
		return &offline
	}
	first := c.probe(ctx, "wwan0", "223.5.5.5")
	if first != nil && *first {
		return first
	}
	second := c.probe(ctx, "wwan0", "1.1.1.1")
	if first == nil && second != nil && !*second {
		return nil
	}
	return second
}

func (c *Controller) refreshEndpoint(ctx context.Context) bool {
	raw, err := os.ReadFile(WireGuardConfPath)
	if err != nil || peerCount(string(raw)) != 1 {
		return false
	}
	var peer, endpoint string
	for _, line := range nonEmptyLines(string(raw)) {
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		switch strings.ToLower(strings.TrimSpace(k)) {
		case "publickey":
			peer = strings.TrimSpace(v)
		case "endpoint":
			endpoint = strings.TrimSpace(v)
		}
	}
	host, port, err := net.SplitHostPort(endpoint)
	if err != nil || net.ParseIP(host) != nil || peer == "" {
		return false
	}
	// Resolve on the underlay even if forwarding DNS over home is broken.
	resolver := &net.Resolver{PreferGo: true, Dial: underlayDNS}
	lookup, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	ips, err := resolver.LookupIP(lookup, "ip4", host)
	if err != nil || len(ips) == 0 {
		return false
	}
	_, err = c.Runner.Run(ctx, "wg", "set", "home", "peer", peer, "endpoint", net.JoinHostPort(ips[0].String(), port))
	return err == nil
}
