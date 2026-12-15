package agent

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"runtime"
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
type pinAttempt struct {
	count int
	until time.Time
}
type pinLimiter struct {
	mu   sync.Mutex
	byIP map[string]pinAttempt
}

func (l *pinLimiter) check(ip string, failed bool) bool {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.byIP == nil {
		l.byIP = map[string]pinAttempt{}
	}
	now := time.Now()
	for k, v := range l.byIP {
		if now.After(v.until) {
			delete(l.byIP, k)
		}
	}
	a := l.byIP[ip]
	if a.count >= 8 {
		return false
	}
	if failed {
		a.count++
		a.until = now.Add(time.Minute)
		l.byIP[ip] = a
	}
	return true
}

func (s *Server) access(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Frame-Options", "DENY")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		in := localInterface(r)
		// Requests with no local socket exist only in the httptest in-memory handler.
		if r.Context().Value(http.LocalAddrContextKey) == nil && s.feed == nil && IsAllowedLocalClient(r.RemoteAddr) {
			if RequiresPIN(r.RemoteAddr, "/api/test") {
				in = "wlan0"
			} else {
				in = "lo"
			}
		}
		if in == "" {
			http.Error(w, "Forbidden", 403)
			return
		}
		if in == "wlan0" && s.feed != nil {
			if s.feed.get().WiFiRole != "ap" || !clientIP(r.Context().Value(http.LocalAddrContextKey).(net.Addr).String()).Equal(net.ParseIP("10.42.0.1")) {
				http.Error(w, "Forbidden", 403)
				return
			}
			dst := clientIP(r.Context().Value(http.LocalAddrContextKey).(net.Addr).String()).String()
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
			case "/api/v1/status", "/api/v1/version", "/api/v1/sms/archive", "/api/v1/auth/pin", "/api/v1/sms/webhook", "/api/v1/vpn/wireguard", "/api/v1/euicc/info", "/api/v1/diagnostics", "/api/v1/logs":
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
		if c.trial.until() != 0 && path != "/api/v1/network/trial" {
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
	const cert = "/opt/mysticks/data/hotspot.crt"
	const key = "/opt/mysticks/data/hotspot.key"
	if _, err := tls.LoadX509KeyPair(cert, key); err != nil {
		k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if err != nil {
			return err
		}
		serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 125))
		if err != nil {
			return err
		}
		tmpl := &x509.Certificate{SerialNumber: serial, NotBefore: time.Date(2025, 1, 1, 0, 0, 0, 0, time.UTC), NotAfter: time.Date(2036, 1, 1, 0, 0, 0, 0, time.UTC), IPAddresses: []net.IP{net.ParseIP("10.42.0.1")}, KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
		der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &k.PublicKey, k)
		if err != nil {
			return err
		}
		priv, _ := x509.MarshalECPrivateKey(k)
		if err = writeAtomic(key, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: priv}), 0600); err != nil {
			return err
		}
		if err = writeAtomic(cert, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0600); err != nil {
			return err
		}
	}
	srv := &http.Server{Handler: s.Handler(), ReadTimeout: 15 * time.Second, ReadHeaderTimeout: 5 * time.Second, WriteTimeout: 90 * time.Second, IdleTimeout: 45 * time.Second, TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12}}
	listener, err := net.Listen("tcp4", ":17943")
	if err != nil {
		return err
	}
	go func() { <-ctx.Done(); _ = srv.Close() }()
	go func() {
		if e := srv.ServeTLS(listener, cert, key); e != nil && e != http.ErrServerClosed {
			fmt.Fprintln(os.Stderr, "hotspot HTTPS stopped")
		}
	}()
	return nil
}
