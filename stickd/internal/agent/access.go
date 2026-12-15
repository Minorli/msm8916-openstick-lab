package agent

import (
	"context"
	"crypto/tls"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"os"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
)

func clientIP(addr string) net.IP {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		host = addr
	}
	return net.ParseIP(strings.Trim(host, "[]"))
}
func isLoopback(r *http.Request) bool { return clientIP(r.RemoteAddr).IsLoopback() }
func localInterface(r *http.Request) string {
	if isLoopback(r) {
		return "lo"
	}
	addr, ok := r.Context().Value(http.LocalAddrContextKey).(net.Addr)
	if !ok {
		return ""
	}
	dst, src := clientIP(addr.String()), clientIP(r.RemoteAddr)
	for _, name := range []string{"usb0", "wlan0"} {
		iface, err := net.InterfaceByName(name)
		if err != nil {
			continue
		}
		addrs, _ := iface.Addrs()
		for _, a := range addrs {
			if n, ok := a.(*net.IPNet); ok && n.IP.To4() != nil && n.IP.Equal(dst) && n.Contains(src) {
				return name
			}
		}
	}
	return ""
}

type apContext struct{}
type ingressContext struct{}

// ingress names the interface a request arrived on: "lo", "usb0" or "wlan0".
func ingress(r *http.Request) string {
	v, _ := r.Context().Value(ingressContext{}).(string)
	return v
}

type pinAttempt struct {
	count int
	last  time.Time
}

// pinLimiter throttles guesses per client and across all clients, so moving to
// another address on the hotspot or USB network does not reset the budget.
type pinLimiter struct {
	mu          sync.Mutex
	byIP        map[string]pinAttempt
	global      int
	lastFail    time.Time
	lockedUntil time.Time
	now         func() time.Time
}

const (
	pinPerClientLimit = 5
	pinGlobalFree     = 10
)

func (l *pinLimiter) clock() time.Time {
	if l.now != nil {
		return l.now()
	}
	return time.Now()
}

// blocked reports how long the client must wait before another PIN attempt.
func (l *pinLimiter) blocked(ip string) time.Duration {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.clock()
	for k, v := range l.byIP {
		if now.Sub(v.last) > 10*time.Minute {
			delete(l.byIP, k)
		}
	}
	if now.Before(l.lockedUntil) {
		return l.lockedUntil.Sub(now)
	}
	if a := l.byIP[ip]; a.count >= pinPerClientLimit {
		if until := a.last.Add(time.Minute); now.Before(until) {
			return until.Sub(now)
		}
	}
	return 0
}

func (l *pinLimiter) fail(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.clock()
	if l.byIP == nil {
		l.byIP = map[string]pinAttempt{}
	}
	a := l.byIP[ip]
	a.count++
	a.last = now
	l.byIP[ip] = a
	if now.Sub(l.lastFail) > time.Hour {
		l.global = 0
	}
	l.global++
	l.lastFail = now
	if l.global >= pinGlobalFree {
		l.lockedUntil = now.Add(min(30*time.Second<<min(l.global-pinGlobalFree, 7), time.Hour))
	}
}

// A correct PIN clears only that client's count. The global budget decays with time.
func (l *pinLimiter) succeed(ip string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.byIP, ip)
}

func retryAfter(w http.ResponseWriter, wait time.Duration) {
	w.Header().Set("Retry-After", strconv.Itoa(int(wait.Seconds())+1))
	writeError(w, http.StatusTooManyRequests, fmt.Sprintf("PIN 尝试过多，请 %d 秒后重试", int(wait.Seconds())+1))
}

func (s *Server) access(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		in := localInterface(r)
		// Requests with no local socket exist only in the httptest in-memory handler.
		if r.Context().Value(http.LocalAddrContextKey) == nil && s.feed == nil && IsAllowedLocalClient(r.RemoteAddr) {
			switch ip := clientIP(r.RemoteAddr).String(); {
			case strings.HasPrefix(ip, "10.42.0."):
				in = "wlan0"
			case strings.HasPrefix(ip, "192.168.68."):
				in = "usb0"
			default:
				in = "lo"
			}
		}
		if in == "" {
			http.Error(w, "Forbidden", 403)
			return
		}
		r = r.WithContext(context.WithValue(r.Context(), ingressContext{}, in))
		if in == "wlan0" && s.feed != nil {
			ip := hotspotIP(s.feed.get())
			if ip == nil || !clientIP(r.Context().Value(http.LocalAddrContextKey).(net.Addr).String()).Equal(ip) {
				http.Error(w, "Forbidden", 403)
				return
			}
			dst := ip.String()
			if r.TLS == nil {
				if r.Method == "GET" && r.URL.Path == "/" {
					http.Redirect(w, r, "https://"+net.JoinHostPort(dst, "17943")+"/", 307)
				} else {
					writeError(w, 403, "热点管理请使用 HTTPS 17943")
				}
				return
			}
			r = r.WithContext(context.WithValue(r.Context(), apContext{}, true))
		}
		if s.feed != nil && strings.HasPrefix(r.URL.Path, "/api/") {
			host := r.Host
			if h, _, err := net.SplitHostPort(host); err == nil {
				host = h
			}
			if net.ParseIP(strings.Trim(host, "[]")) == nil && !(host == "localhost" && isLoopback(r)) {
				writeError(w, 403, "请使用管理 IP")
				return
			}
		}
		if origin := r.Header.Get("Origin"); origin != "" {
			u, err := url.Parse(origin)
			if err != nil || u.Host != r.Host || net.ParseIP(u.Hostname()) == nil {
				writeError(w, 403, "来源不匹配")
				return
			}
		}
		if r.Method == "POST" {
			if !strings.HasPrefix(strings.ToLower(r.Header.Get("Content-Type")), "application/json") {
				writeError(w, 415, "仅接受 JSON")
				return
			}
			r.Body = http.MaxBytesReader(w, r.Body, 64<<10)
		}
		next.ServeHTTP(w, r)
	})
}

// Only commands independent of the rollback snapshot may run during a trial.
// New mutations default to blocked until their interaction with rollback is known.
func allowedDuringTrial(path string) bool {
	switch path {
	case "/api/v1/network/trial", "/api/v1/system/leds", "/api/v1/traffic/reset",
		"/api/v1/sms/send", "/api/v1/sms/delete", "/api/v1/sms/webhook",
		"/api/v1/voice/hangup", "/api/v1/voice/accept", "/api/v1/voice/dtmf", "/api/v1/voice/clear":
		return true
	}
	return false
}

func (s *Server) commandGate(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		path := r.URL.Path
		if !strings.HasPrefix(path, "/api/") {
			next.ServeHTTP(w, r)
			return
		}
		if !isLoopback(r) && (path == "/api/v1/vpn/wireguard" || path == "/api/v1/auth/pin" || path == "/api/v1/logs" || path == "/api/v1/sms/webhook" || path == "/api/v1/usb/protocol" || strings.HasPrefix(path, "/api/v1/euicc/")) {
			writeError(w, 403, "请使用已连接的 Mac 操作")
			return
		}
		if r.Method == "GET" {
			switch path {
			case "/api/v1/status", "/api/v1/preflight", "/api/v1/version", "/api/v1/sms/archive", "/api/v1/auth/pin", "/api/v1/sms/webhook", "/api/v1/vpn/wireguard", "/api/v1/euicc/info", "/api/v1/diagnostics", "/api/v1/logs":
				next.ServeHTTP(w, r)
				return
			default:
				writeError(w, 405, "需要 POST")
				return
			}
		} else if r.Method != "POST" {
			writeError(w, 405, "方法无效")
			return
		}
		if path == "/api/v1/auth/verify" {
			next.ServeHTTP(w, r)
			return
		}
		if s.feed != nil {
			id := r.Header.Get("X-MySticks-Device")
			if (id == "" && r.Method == "POST") || (id != "" && id != boardID()) {
				writeError(w, 409, "请重新连接并验证设备")
				return
			}
			if !isLoopback(r) && (path == "/api/v1/vpn/wireguard" || path == "/api/v1/work-mode" || path == "/api/v1/wifi/connect" || path == "/api/v1/routes/home" || path == "/api/v1/wifi/hotspot") {
				// The browser uses the restricted network plan endpoint.
				writeError(w, 403, "请使用网络试用")
				return
			}
		}
		c := s.Controller
		if c == nil {
			writeError(w, 503, "服务未启动")
			return
		}
		c.ops.Lock()
		defer c.ops.Unlock()
		if r.Context().Err() != nil {
			return
		}
		if c.trial.until() != 0 && !allowedDuringTrial(path) {
			writeError(w, 409, "请先确认或回退试用配置")
			return
		}
		ctx, cancel := context.WithTimeout(context.WithoutCancel(r.Context()), 75*time.Second)
		defer cancel()
		next.ServeHTTP(w, r.WithContext(ctx))
		s.kick()
	})
}

func (s *Server) StartHotspotTLS(ctx context.Context) error {
	if runtime.GOOS != "linux" {
		return nil
	}
	srv := &http.Server{Handler: s.Handler(), ReadTimeout: 15 * time.Second, ReadHeaderTimeout: 5 * time.Second, WriteTimeout: 90 * time.Second, IdleTimeout: 45 * time.Second, TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12, GetCertificate: s.feed.getCertificate}}
	listener, err := net.Listen("tcp4", ":17943")
	if err != nil {
		return err
	}
	go func() { <-ctx.Done(); _ = srv.Close() }()
	go func() {
		if e := srv.ServeTLS(listener, "", ""); e != nil && e != http.ErrServerClosed {
			fmt.Fprintln(os.Stderr, "hotspot HTTPS stopped")
		}
	}()
	return nil
}
