package agent

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"fmt"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
)

// ValidateWebhook accepts Bark or JSON endpoints. Messages often carry login
// codes, so plain HTTP is allowed only to a private or loopback address.
func ValidateWebhook(raw, kind string) error {
	switch kind {
	case "", "bark", "json":
	default:
		return fmt.Errorf("推送类型仅支持 Bark 或 JSON")
	}
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return nil
	}
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" || u.User != nil || (u.Scheme != "https" && u.Scheme != "http") {
		return fmt.Errorf("推送地址需为完整的 http(s) 地址")
	}
	if u.Scheme == "http" {
		ip := net.ParseIP(u.Hostname())
		if ip == nil || !(ip.IsPrivate() || ip.IsLoopback()) {
			return fmt.Errorf("外部推送地址需使用 HTTPS，以免验证码明文传输")
		}
	}
	return nil
}

const ConfigFilePath = "/opt/mysticks/config.json"

type AgentConfig struct {
	AirplaneMode     bool   `json:"airplane_mode"`
	UserDisabledData bool   `json:"user_disabled_data"`
	LEDsMuted        *bool  `json:"leds_muted,omitempty"`
	Standalone       string `json:"standalone,omitempty"`
	WGMode           string `json:"wg_mode,omitempty"`
	Roaming          *bool  `json:"roaming,omitempty"`

	WebPIN            string   `json:"web_pin"`
	DeviceToken       string   `json:"device_token,omitempty"`
	AutoCleanSIMSlots bool     `json:"auto_clean_sim_slots"`
	WebhookFilter     string   `json:"webhook_filter,omitempty"`
	WebhookURL        string   `json:"webhook_url"`
	WebhookKind       string   `json:"webhook_kind"` // "bark" | "json"
	HomeDNSSuffixes   []string `json:"home_dns_suffixes,omitempty"`
	HomeDNSServer     string   `json:"home_dns_server,omitempty"`
}

type ConfigStore struct {
	mu   sync.RWMutex
	path string
	err  error
	cfg  AgentConfig
}

func NewConfigStore(path string) *ConfigStore {
	if path == "" {
		path = ConfigFilePath
	}
	cs := &ConfigStore{path: path}
	cs.loadOrInit()
	return cs
}

func (c *ConfigStore) loadOrInit() {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.cfg.WebhookKind = "json"
	if c.err = readJSON(c.path, &c.cfg); c.err != nil {
		return
	}
	changed := false
	if c.cfg.WebPIN == "" {
		c.cfg.WebPIN = generateRandomPIN(6)
		changed = true
	}
	if len(c.cfg.DeviceToken) < 32 {
		c.cfg.DeviceToken = generateToken()
		changed = c.cfg.DeviceToken != "" || changed
	}
	if changed {
		c.err = persistJSON(c.path, c.cfg)
	}
}

// generateToken returns a 256-bit secret the paired Mac reads over ADB loopback.
func generateToken() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return ""
	}
	return hex.EncodeToString(b)
}

func secretEqual(provided, expected string) bool {
	return expected != "" && subtle.ConstantTimeCompare([]byte(provided), []byte(expected)) == 1
}

func (c *ConfigStore) Get() AgentConfig {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return c.cfg
}

func (c *ConfigStore) Update(mutate func(*AgentConfig)) error {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.err != nil {
		return c.err
	}
	next := c.cfg
	mutate(&next)
	if err := persistJSON(c.path, next); err != nil {
		return err
	}
	c.cfg = next
	return nil
}

func generateRandomPIN(digits int) string {
	var sb strings.Builder
	for i := 0; i < digits; i++ {
		n, err := rand.Int(rand.Reader, big.NewInt(10))
		if err != nil {
			sb.WriteByte('7')
		} else {
			sb.WriteByte(byte('0' + n.Int64()))
		}
	}
	return sb.String()
}

// RequiresPIN supports address-only legacy tests. The live access middleware
// identifies hotspot clients by ingress address and verified AP role.
func RequiresPIN(remoteAddr, path string) bool {
	if path == "/" || path == "/healthz" || path == "/api/v1/version" || path == "/api/v1/auth/verify" {
		return false
	}
	if !strings.HasPrefix(path, "/api/") {
		return false
	}
	host := remoteAddr
	if idx := strings.LastIndex(remoteAddr, ":"); idx != -1 && !strings.HasSuffix(remoteAddr, "]") {
		host = remoteAddr[:idx]
	}
	host = strings.Trim(host, "[]")
	return strings.HasPrefix(host, "10.42.0.")
}

type trustedContext struct{}

// trusted is true for loopback and for the paired Mac's device token, which may
// see SIM identifiers. A PIN only unlocks the browser console.
func trusted(r *http.Request) bool {
	return isLoopback(r) || r.Context().Value(trustedContext{}) == true
}

// Every interface except loopback needs a credential: the paired Mac sends its
// device token, a browser on the hotspot or USB network sends the PIN.
func (s *Server) needsCredential(r *http.Request) bool {
	switch r.URL.Path {
	case "/api/v1/auth/verify", "/api/v1/version":
		return false
	}
	if !strings.HasPrefix(r.URL.Path, "/api/") {
		return false
	}
	if r.Context().Value(apContext{}) == true {
		return true
	}
	switch ingress(r) {
	case "usb0", "wlan0":
		return true
	case "lo":
		return false
	}
	return s.feed == nil && RequiresPIN(r.RemoteAddr, r.URL.Path)
}

func (s *Server) pinAuthMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !s.needsCredential(r) {
			next.ServeHTTP(w, r)
			return
		}
		var cfg AgentConfig
		if s.Config != nil {
			cfg = s.Config.Get()
		}
		if secretEqual(strings.TrimSpace(r.Header.Get("X-MySticks-Token")), cfg.DeviceToken) {
			next.ServeHTTP(w, r.WithContext(context.WithValue(r.Context(), trustedContext{}, true)))
			return
		}
		if cfg.WebPIN == "" {
			writeError(w, 403, "管理 PIN 尚未配置")
			return
		}
		provided := strings.TrimSpace(r.Header.Get("X-MySticks-PIN"))
		if provided == "" {
			auth := strings.TrimSpace(r.Header.Get("Authorization"))
			if strings.HasPrefix(auth, "Bearer ") {
				provided = strings.TrimSpace(strings.TrimPrefix(auth, "Bearer "))
			}
		}
		if provided == "" {
			writeJSON(w, http.StatusUnauthorized, map[string]any{"error": "需要输入管理 PIN", "pin_required": true})
			return
		}
		ip := clientIP(r.RemoteAddr).String()
		if wait := s.attempts.blocked(ip); wait > 0 {
			retryAfter(w, wait)
			return
		}
		if !secretEqual(provided, cfg.WebPIN) {
			s.attempts.fail(ip)
			writeJSON(w, http.StatusUnauthorized, map[string]any{"error": "PIN 错误", "pin_required": true})
			return
		}
		s.attempts.succeed(ip)
		next.ServeHTTP(w, r)
	})
}

// SSHRootPasswordLogin reports whether sshd accepts a password for root while
// root has a usable password. Anyone who knows the hotspot password could then
// try to bypass the web PIN with SSH.
func SSHRootPasswordLogin(ctx context.Context, r CommandRunner) bool {
	data, err := os.ReadFile("/etc/shadow")
	if err != nil {
		return false
	}
	usable := false
	for _, line := range strings.Split(string(data), "\n") {
		if parts := strings.Split(line, ":"); len(parts) > 1 && parts[0] == "root" {
			usable = parts[1] != "" && !strings.HasPrefix(parts[1], "!") && !strings.HasPrefix(parts[1], "*")
		}
	}
	if !usable {
		return false
	}
	out, err := r.Run(ctx, "sshd", "-T")
	if err != nil {
		return false
	}
	return SSHDAllowsRootPassword(out)
}

// SSHDAllowsRootPassword parses `sshd -T`, which prints effective lowercase settings.
func SSHDAllowsRootPassword(effective string) bool {
	root, password := false, false
	for _, line := range nonEmptyLines(effective) {
		f := strings.Fields(line)
		if len(f) < 2 {
			continue
		}
		switch f[0] {
		case "permitrootlogin":
			root = f[1] == "yes"
		case "passwordauthentication":
			password = f[1] == "yes"
		}
	}
	return root && password
}

// CheckWeakRootPassword inspects /etc/shadow safely without ever returning any hash.
// Returns true if root has an empty password or disabled/default marker worthy of attention.
func CheckWeakRootPassword() bool {
	data, err := os.ReadFile("/etc/shadow")
	if err != nil {
		return false
	}
	for _, line := range strings.Split(string(data), "\n") {
		if !strings.HasPrefix(line, "root:") {
			continue
		}
		parts := strings.Split(line, ":")
		if len(parts) < 2 {
			return false
		}
		hash := parts[1]
		// Empty password or legacy DES/MD5 weak scheme
		if hash == "" || strings.HasPrefix(hash, "$1$") {
			return true
		}
		return false
	}
	return false
}
