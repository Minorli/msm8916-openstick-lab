package agent

import (
	"context"
	"encoding/binary"
	"io"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	evKey           uint16 = 1
	keyRestart      uint16 = 408
	btnBounceMin           = 20 * time.Millisecond
	btnLongPressMin        = 2500 * time.Millisecond
	btnLongPressMax        = 10 * time.Second
	btnDoubleGap           = 380 * time.Millisecond
)

type buttonGesture int

const (
	gestureShort buttonGesture = iota + 1
	gestureDouble
	gestureLong
)

// FindHardwareButtonDevice locates the Linux evdev node for the onboard GPIO button (e.g. "GPIO Buttons").
func FindHardwareButtonDevice() string {
	return findHardwareButtonIn("/sys/class/input", "/dev/input")
}

func findHardwareButtonIn(sysInputDir, devInputDir string) string {
	matches, _ := filepath.Glob(filepath.Join(sysInputDir, "event*", "device", "name"))
	sort.Strings(matches)
	for _, m := range matches {
		b, err := os.ReadFile(m)
		if err != nil {
			continue
		}
		name := strings.TrimSpace(string(b))
		if strings.EqualFold(name, "GPIO Buttons") || strings.Contains(strings.ToLower(name), "gpio-keys") {
			eventName := filepath.Base(filepath.Dir(filepath.Dir(m)))
			devPath := filepath.Join(devInputDir, eventName)
			if st, err := os.Stat(devPath); err == nil && !st.IsDir() {
				return devPath
			}
		}
	}
	return ""
}

// buttonDetector classifies press/release timestamps into short, double, and long gestures.
type buttonDetector struct {
	mu           sync.Mutex
	pressed      bool
	pressAt      time.Time
	pendingShort *time.Timer
	doubleWindow time.Duration
	onGesture    func(buttonGesture)
}

func newButtonDetector(doubleWindow time.Duration, onGesture func(buttonGesture)) *buttonDetector {
	if doubleWindow <= 0 {
		doubleWindow = btnDoubleGap
	}
	return &buttonDetector{
		doubleWindow: doubleWindow,
		onGesture:    onGesture,
	}
}

func (d *buttonDetector) handleEdge(pressed bool, at time.Time) {
	d.mu.Lock()
	if pressed {
		d.pressed = true
		d.pressAt = at
		d.mu.Unlock()
		return
	}
	if !d.pressed {
		d.mu.Unlock()
		return
	}
	d.pressed = false
	held := at.Sub(d.pressAt)
	if held < btnBounceMin || held > btnLongPressMax {
		d.mu.Unlock()
		return
	}
	if held >= btnLongPressMin {
		if d.pendingShort != nil {
			d.pendingShort.Stop()
			d.pendingShort = nil
		}
		d.mu.Unlock()
		d.onGesture(gestureLong)
		return
	}
	// Short press: if another short press is pending within doubleWindow, fire double!
	if d.pendingShort != nil {
		stopped := d.pendingShort.Stop()
		d.pendingShort = nil
		d.mu.Unlock()
		if stopped {
			d.onGesture(gestureDouble)
		}
		return
	}
	d.pendingShort = time.AfterFunc(d.doubleWindow, func() {
		d.mu.Lock()
		d.pendingShort = nil
		d.mu.Unlock()
		d.onGesture(gestureShort)
	})
	d.mu.Unlock()
}

func (d *buttonDetector) stop() {
	d.mu.Lock()
	if d.pendingShort != nil {
		d.pendingShort.Stop()
		d.pendingShort = nil
	}
	d.mu.Unlock()
}

// StartHardwareButtonListener monitors the onboard GPIO button without polling (blocking evdev read).
// Gestures:
//   - Short press: toggle LEDs muted (safe, instant visual feedback)
//   - Double press: toggle WireGuard egress mode (home <-> global)
//   - Long press (>=2.5s): toggle Wi-Fi hotspot ON/OFF
func StartHardwareButtonListener(ctx context.Context, s *Server) {
	if s == nil || s.Controller == nil {
		return
	}
	devPath := FindHardwareButtonDevice()
	if devPath == "" {
		return
	}
	f, err := os.Open(devPath)
	if err != nil {
		log.Printf("[button] cannot open %s: %v", devPath, err)
		return
	}
	if err := grabEvdev(f.Fd()); err != nil {
		log.Printf("[button] warning: EVIOCGRAB on %s failed (%v); systemd-logind may still intercept KEY_RESTART", devPath, err)
	}
	log.Printf("[button] exclusively grabbed %s (short=LEDs, double=WG home/global, long>=2.5s=WiFi AP)", devPath)

	actions := make(chan buttonGesture, 4)
	detector := newButtonDetector(btnDoubleGap, func(g buttonGesture) {
		select {
		case actions <- g:
		default:
		}
	})

	// Close evdev fd on context cancel to unblock Read.
	go func() {
		<-ctx.Done()
		detector.stop()
		ungrabEvdev(f.Fd())
		_ = f.Close()
	}()

	// Action executor (serialized so rapid presses never overlap).
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case g := <-actions:
				executeButtonGesture(ctx, s, g)
			}
		}
	}()

	// Blocking 24-byte Linux ARM64 struct input_event reader (0% idle CPU).
	go func() {
		defer f.Close()
		var buf [24]byte
		for {
			if _, err := io.ReadFull(f, buf[:]); err != nil {
				return
			}
			evType := binary.LittleEndian.Uint16(buf[16:18])
			evCode := binary.LittleEndian.Uint16(buf[18:20])
			evVal := int32(binary.LittleEndian.Uint32(buf[20:24]))
			if evType != evKey || evCode != keyRestart {
				continue
			}
			if evVal == 1 {
				log.Printf("[button] key=%d down", evCode)
				detector.handleEdge(true, time.Now())
			} else if evVal == 0 {
				log.Printf("[button] key=%d up", evCode)
				detector.handleEdge(false, time.Now())
			}
		}
	}()
}

func executeButtonGesture(ctx context.Context, s *Server, g buttonGesture) {
	c := s.Controller
	snap := s.feed.get()
	opCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()

	switch g {
	case gestureShort:
		nextMuted := !snap.LEDsMuted
		if err := c.SetLEDsMuted(nextMuted); err != nil {
			log.Printf("[button] short press LED toggle failed: %v", err)
			return
		}
		if nextMuted {
			log.Printf("[button] short press -> LEDs muted")
			c.timeline.add("机身按键短按：已开启熄灯模式")
		} else {
			log.Printf("[button] short press -> LEDs restored")
			c.timeline.add("机身按键短按：已恢复状态指示灯")
		}
		s.kick()

	case gestureDouble:
		if !snap.WGConfigured {
			c.timeline.add("机身按键双击：尚未配置 WireGuard 回家隧道")
			return
		}
		nextMode := "global"
		if snap.WGEgressMode == "global" {
			nextMode = "home"
		}
		if err := c.SetWireGuardEgressMode(opCtx, nextMode, snap.HomeSubnets, snap.HomeDNSServer); err != nil {
			log.Printf("[button] double press WG toggle failed: %v", err)
			c.timeline.add("机身按键双击：切换 WireGuard 出口失败")
			return
		}
		if nextMode == "global" {
			c.timeline.add("机身按键双击：回家隧道已切为全局出口")
		} else {
			c.timeline.add("机身按键双击：回家隧道已切为仅内网分流")
		}
		s.kick()

	case gestureLong:
		nextWiFi := !snap.WiFiEnabled
		if err := c.SetHotspotEnabled(opCtx, nextWiFi); err != nil {
			log.Printf("[button] long press WiFi toggle failed: %v", err)
			c.timeline.add("机身按键长按：切换 Wi-Fi 热点失败")
			return
		}
		if nextWiFi {
			c.timeline.add("机身按键长按：已开启 Wi-Fi 热点")
		} else {
			c.timeline.add("机身按键长按：已关闭 Wi-Fi 热点")
		}
		s.kick()
	}
}
