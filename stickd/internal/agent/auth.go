package agent

import (
	"crypto/rand"
	"math/big"
	"net/http"
	"os"
	"strings"
	"sync"
)

const ConfigFilePath = "/opt/mysticks/config.json"

type AgentConfig struct {
	AirplaneMode     bool   `json:"airplane_mode"`
	UserDisabledData bool   `json:"user_disabled_data"`
	LEDsMuted        *bool  `json:"leds_muted,omitempty"`
	Standalone       string `json:"standalone,omitempty"`
	WGMode           string `json:"wg_mode,omitempty"`
	Roaming          *bool  `json:"roaming,omitempty"`

	WebPIN            string   `json:"web_pin"`
	AutoCleanSIMSlots bool     `json:"auto_clean_sim_slots"`
	WebhookFilter     string   `json:"webhook_filter,omitempty"`
	WebhookURL        string   `json:"webhook_url"`
	WebhookKind       string   `json:"webhook_kind"` // "bark" | "json" | "telegram"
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
	if c.cfg.WebPIN == "" {
		c.cfg.WebPIN = generateRandomPIN(6)
		c.err = persistJSON(c.path, c.cfg)
	}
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

// RequiresPIN returns true when a request arrives from a shared Wi-Fi hotspot client
// (10.42.0.0/24) targeting an API endpoint, protecting SMS & stick settings from Wi-Fi guests.
// Loopback (ADB forward) and USB NCM direct (192.168.68.0/24) remain seamless for MySticks.app.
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

func (s *Server) pinAuthMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !RequiresPIN(r.RemoteAddr, r.URL.Path) && !(r.Context().Value(apContext{}) == true && strings.HasPrefix(r.URL.Path, "/api/") && r.URL.Path != "/api/v1/auth/verify") {
			next.ServeHTTP(w, r)
			return
		}
		pin := ""
		if s.Config != nil {
			pin = s.Config.Get().WebPIN
		}
		if pin == "" {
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
		ip := clientIP(r.RemoteAddr).String()
		if !s.attempts.check(ip, provided != "" && provided != pin) {
			writeError(w, 429, "请稍后重试")
			return
		}
		if provided != pin {
			writeJSON(w, http.StatusUnauthorized, map[string]any{
				"error":        "需要输入管理 PIN（热点共享保护已开启）",
				"pin_required": true,
			})
			return
		}
		next.ServeHTTP(w, r)
	})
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
