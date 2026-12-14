package agent

import "time"

// AgentVersion and ProtocolVersion are injected or bumped on release.
var (
	AgentVersion    = "0.4.0"
	ProtocolVersion = 1
	BinarySHA256    = "dev"
)

type Manifest struct {
	AgentVersion    string   `json:"agent_version"`
	ProtocolVersion int      `json:"protocol_version"`
	Arch            string   `json:"arch"`
	SHA256          string   `json:"sha256"`
	Capabilities    []string `json:"capabilities"`
	BuiltAt         string   `json:"built_at"`
}

func DefaultCapabilities() []string {
	return []string{
		"telemetry.v1",
		"wifi.ap",
		"wifi.sta",
		"usb.gadget.configfs",
		"routes.option121",
		"sim.mux.gpio",
		"modem.mmcli",
		"sms.mmcli",
		"voice.mmcli",
		"socks5.builtin",
		"diagnostics.readonly",
		"powerbank.watchdog",
		"web.ui",
	}
}

type HealthResponse struct {
	Status          string   `json:"status"`
	AgentVersion    string   `json:"agent_version"`
	ProtocolVersion int      `json:"protocol_version"`
	SHA256          string   `json:"sha256"`
	Hostname        string   `json:"hostname"`
	UptimeSeconds   int64    `json:"uptime_seconds"`
	Capabilities    []string `json:"capabilities"`
}

type ConnectedClient struct {
	Name       string `json:"name"`
	IPAddress  string `json:"ip_address"`
	SignalRSSI int    `json:"signal_rssi"`
}

type ScannedWiFi struct {
	SSID     string `json:"ssid"`
	Signal   int    `json:"signal"`
	Security string `json:"security"`
	Channel  int    `json:"channel"`
	InUse    bool   `json:"in_use"`
}

type LiveSMSItem struct {
	ID        string `json:"id"`
	Number    string `json:"number"`
	Text      string `json:"text"`
	Timestamp string `json:"timestamp"`
	State     string `json:"state"`
}

type StatusSnapshot struct {
	CollectedAt         time.Time         `json:"collected_at"`
	AgentVersion        string            `json:"agent_version"`
	AgentSHA256         string            `json:"agent_sha256"`
	Capabilities        []string          `json:"capabilities"`
	Hostname            string            `json:"hostname"`
	Label               string            `json:"label"`
	Kernel              string            `json:"kernel"`
	OSName              string            `json:"os_name"`
	UptimeSeconds       int               `json:"uptime_seconds"`
	CPUMHz              int               `json:"cpu_mhz"`
	MemTotalMB          int               `json:"mem_total_mb"`
	MemUsedMB           int               `json:"mem_used_mb"`
	DiskSummary         string            `json:"disk_summary"`
	ActiveUSBFunctions  []string          `json:"active_usb_functions"`
	DetectedUSBProtocol string            `json:"detected_usb_protocol"`
	UDCState            string            `json:"udc_state"`
	PowerSource         string            `json:"power_source"` // "usb_host" | "power_bank" | "unknown"
	USBIP               string            `json:"usb_ip"`
	WiFiIP              string            `json:"wifi_ip"`
	WWANIP              string            `json:"wwan_ip"`
	RxBytesTotal        uint64            `json:"rx_bytes_total"`
	TxBytesTotal        uint64            `json:"tx_bytes_total"`
	WiFiEnabled         bool              `json:"wifi_enabled"`
	WiFiRole            string            `json:"wifi_role"` // "ap" | "sta" | "off"
	ConnectedSTASSID    string            `json:"connected_sta_ssid"`
	WiFiSSID            string            `json:"wifi_ssid"`
	WiFiChannel         int               `json:"wifi_channel"`
	WiFiClients         []ConnectedClient `json:"wifi_clients"`
	APN                 string            `json:"apn"`
	ActiveSIMSlot       int               `json:"active_sim_slot"`
	SupportsSIMSwitch   bool              `json:"supports_sim_switch"`
	HomeSubnets         []string          `json:"home_subnets"`
	HomeRoutingMode     string            `json:"home_routing_mode"` // "split" | "full"
	VPNStatusSummary    string            `json:"vpn_status_summary"`
	ModemState          string            `json:"modem_state"`
	ModemFailedReason   string            `json:"modem_failed_reason"`
	ModemRevision       string            `json:"modem_revision"`
	OperatorName        string            `json:"operator_name"`
	RegistrationState   string            `json:"registration_state"`
	AccessTech          string            `json:"access_tech"`
	SignalPercent       int               `json:"signal_percent"`
	SupportedBands      []string          `json:"supported_bands"`
	VoiceEmergencyOnly  bool              `json:"voice_emergency_only"`
	HasSoundCard        bool              `json:"has_sound_card"`
	SMSItems            []LiveSMSItem     `json:"sms_items"`
	SOCKS5Running       bool              `json:"socks5_running"`
	SOCKS5Port          int               `json:"socks5_port"`
}
