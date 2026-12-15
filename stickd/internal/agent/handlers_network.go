package agent

import (
	"encoding/json"
	"net/http"
)

func (s *Server) handleWorkMode(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Mode string `json:"mode"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SetWorkMode(r.Context(), req.Mode); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "mode": req.Mode})
}

func (s *Server) handleSpeedTest(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Region string `json:"region"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	res, err := s.Controller.RunSpeedTest(r.Context(), req.Region)
	if err != nil {
		writeError(w, http.StatusBadGateway, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, res)
}

func (s *Server) handleHotspot(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Enabled  *bool  `json:"enabled"`
		SSID     string `json:"ssid"`
		Password string `json:"password"`
		Channel  int    `json:"channel"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if req.SSID != "" {
		if err := ValidateHotspot(req.SSID, req.Password); err != nil {
			writeError(w, http.StatusBadRequest, err.Error())
			return
		}
		if err := s.Controller.UpdateHotspot(r.Context(), req.SSID, req.Password, req.Channel); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	} else if req.Enabled != nil {
		if err := s.Controller.SetHotspotEnabled(r.Context(), *req.Enabled); err != nil {
			writeError(w, http.StatusInternalServerError, err.Error())
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleWiFiScan(w http.ResponseWriter, r *http.Request) {
	if r.Context().Value(apContext{}) == true {
		writeError(w, http.StatusConflict, "热点连接中扫描会中断当前 Wi-Fi，请改用 USB 扫描或手动输入网络名连接")
		return
	}
	nets, err := s.Controller.ScanWiFi(r.Context())
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"networks": nets})
}

func (s *Server) handleWiFiConnect(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		SSID     string `json:"ssid"`
		Password string `json:"password"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.ConnectWiFiSTA(r.Context(), req.SSID, req.Password); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleHomeRoutes(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Subnets         []string `json:"subnets"`
		Mode            string   `json:"mode"` // "split" | "full"
		HomeDNSServer   string   `json:"home_dns_server"`
		HomeDNSSuffixes []string `json:"home_dns_suffixes"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := validateRoutes(req.Subnets, req.Mode, req.HomeDNSServer, req.HomeDNSSuffixes); err != nil {
		writeError(w, 400, err.Error())
		return
	}
	if err := s.Controller.tryNetwork(r.Context(), previousNetwork{ChangedRoute: true}, func() error {
		return s.Controller.ApplyHomeRoutes(r.Context(), req.Subnets, req.Mode, req.HomeDNSServer, req.HomeDNSSuffixes)
	}); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleWireGuard(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodGet {
		inst, conf, act := WireGuardState(r.Context(), s.Controller.Runner)
		writeJSON(w, http.StatusOK, map[string]any{
			"installed":       inst,
			"configured":      conf,
			"active":          act,
			"egress_mode":     ReadWireGuardEgressMode(act),
			"config_redacted": ReadRedactedWireGuardConfig(),
		})
		return
	}
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "GET/POST required")
		return
	}
	var req struct {
		Config        *string  `json:"config"`
		Enabled       *bool    `json:"enabled"`
		EgressMode    *string  `json:"egress_mode"`
		HomeSubnets   []string `json:"home_subnets"`
		HomeDNSServer string   `json:"home_dns_server"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	c, ctx := s.Controller, r.Context()
	var confBytes []byte
	var err error
	if req.Config != nil {
		confBytes, err = c.prepareWireGuard(*req.Config)
		if err != nil {
			writeError(w, 400, err.Error())
			return
		}
	}
	if req.Config == nil && req.Enabled == nil && req.EgressMode == nil {
		writeError(w, 400, "缺少隧道变更")
		return
	}
	err = c.tryNetwork(ctx, previousNetwork{ChangedWG: true}, func() error {
		wasActive := c.trial.state.Active
		if confBytes != nil {
			if wasActive {
				if e := c.SetWireGuardEnabled(ctx, false); e != nil {
					return e
				}
			}
			if e := writeAtomic(WireGuardConfPath, confBytes, 0600); e != nil {
				return e
			}
		}
		if req.EgressMode != nil {
			return c.SetWireGuardEgressMode(ctx, *req.EgressMode, req.HomeSubnets, req.HomeDNSServer)
		}
		if req.Enabled != nil {
			return c.SetWireGuardEgressMode(ctx, map[bool]string{true: "home", false: "off"}[*req.Enabled], req.HomeSubnets, req.HomeDNSServer)
		}
		if wasActive {
			return c.SetWireGuardEnabled(ctx, true)
		}
		return nil
	})
	if err != nil {
		writeError(w, 409, err.Error())
		return
	}
	inst, conf, act := WireGuardState(r.Context(), s.Controller.Runner)
	writeJSON(w, http.StatusOK, map[string]any{
		"ok":              true,
		"installed":       inst,
		"configured":      conf,
		"active":          act,
		"egress_mode":     ReadWireGuardEgressMode(act),
		"config_redacted": ReadRedactedWireGuardConfig(),
	})
}

func (s *Server) handleUSBProtocol(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Protocol string `json:"protocol"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SwitchUSBProtocol(r.Context(), req.Protocol); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func (s *Server) handleSOCKS5(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Enabled bool `json:"enabled"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err := s.Controller.SetSOCKS5(req.Enabled); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "running": s.Controller.Socks.IsRunning(), "port": s.SOCKS5Port})
}
