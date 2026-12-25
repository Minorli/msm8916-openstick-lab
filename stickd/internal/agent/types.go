package agent

import "time"

// AgentVersion and ProtocolVersion are injected or bumped on release.
var (
	AgentVersion    = "1.3.10"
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
		"telemetry.v1", "snapshot.v2", "network.trial", "sms.delivery", "policy.v1",
		"auth.token", "auth.rotate", "preflight.v1", "preflight.v2",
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
		"time.sync",
		"flash.guard",
		"auth.pin",
		"mss.clamping",
		"vpn.wireguard",
		"sms.archive",
		"sms.webhook",
		"bearer.watchdog",
		"euicc.lpac",
		"hw.watchdog",
		"hw.button",
		"lab.hid",
		"lab.hid_keyboard",
		"lab.mass_storage",
		"lab.acm_serial",
		"lab.cell_location",
		"lab.net_guard",
		"lab.sms_commands",
		"lab.file_drop",
		"lab.smart_heal",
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
	MAC        string `json:"mac,omitempty"`
	SignalRSSI int    `json:"signal_rssi"`
	RxBytes    uint64 `json:"rx_bytes,omitempty"`
	TxBytes    uint64 `json:"tx_bytes,omitempty"`
	Blocked    bool   `json:"blocked,omitempty"`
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

type LiveCallItem struct {
	ID          string `json:"id"`
	Number      string `json:"number"`
	Direction   string `json:"direction"` // "incoming" | "outgoing"
	State       string `json:"state"`     // "dialing" | "ringing-out" | "ringing-in" | "active" | "terminated"
	StateReason string `json:"state_reason"`
	AudioPort   string `json:"audio_port"`
}

type DailyTrafficEntry struct {
	Date    string `json:"date"` // YYYY-MM-DD
	RxBytes uint64 `json:"rx_bytes"`
	TxBytes uint64 `json:"tx_bytes"`
}

type StatusSnapshot struct {
	DeviceID          string   `json:"device_id"`
	Sequence          uint64   `json:"sequence"`
	TrafficSource     string   `json:"traffic_source"`
	TrafficWarning    string   `json:"traffic_warning"`
	SIMKey            string   `json:"sim_key"`
	Airplane          bool     `json:"airplane_mode"`
	DataAllowed       bool     `json:"data_allowed"`
	Standalone        string   `json:"standalone"`
	WGHandshake       int64    `json:"wg_handshake"`
	HomeReachable     *bool    `json:"home_reachable"`
	CellularReachable *bool    `json:"cellular_reachable"`
	ArchiveRevision   uint64   `json:"archive_revision"`
	ArchiveError      string   `json:"archive_error"`
	Events            []Event  `json:"events"`
	TrialUntil        int64    `json:"trial_until"`
	Temperature       *float64           `json:"temperature_c,omitempty"`
	ThermalZones      map[string]float64 `json:"thermal_zones,omitempty"`
	Voltage           *float64           `json:"voltage_v,omitempty"`
	Current           *float64           `json:"current_a,omitempty"`
	WatchdogActive       bool               `json:"watchdog_active"`
	WatchdogTimeout      int                `json:"watchdog_timeout_sec,omitempty"`
	HWButtonReady        bool               `json:"hw_button_ready"`
	BamDmuxNoPM          bool               `json:"bam_dmux_nopm"`
	USBHIDActive         bool               `json:"usb_hid_active"`
	HIDJigglerActive     bool               `json:"hid_jiggler_active"`
	USBMassStorageActive bool               `json:"usb_mass_storage_active"`
	USBMassStorageRO     bool               `json:"usb_mass_storage_ro"`
	USBDriveSizeMB       int                `json:"usb_drive_size_mb,omitempty"`
	USBDriveUsedMB       int                `json:"usb_drive_used_mb,omitempty"`
	USBACMActive         bool               `json:"usb_acm_active"`
	TTLFixValue          int                `json:"ttl_fix_value"`
	HotspotLimitMbps     int                `json:"hotspot_limit_mbps"`
	BlockedMACs          []string           `json:"blocked_macs,omitempty"`
	NFTAvailable         bool               `json:"nft_available"`
	SmartHealEnabled     bool               `json:"smart_heal_enabled"`
	SmartHealCount       int                `json:"smart_heal_count"`
	LastSmartHealAt      int64              `json:"last_smart_heal_at,omitempty"`
	LastSmartHealReason  string             `json:"last_smart_heal_reason,omitempty"`
	SMSCommandsEnabled   bool               `json:"sms_commands_enabled"`
	DropzoneFileCount    int                `json:"dropzone_file_count"`
	DropzoneUsedBytes    uint64             `json:"dropzone_used_bytes"`
	IPv6              string   `json:"wwan_ipv6"`

	CollectedAt         time.Time           `json:"collected_at"`
	AgentVersion        string              `json:"agent_version"`
	AgentSHA256         string              `json:"agent_sha256"`
	Capabilities        []string            `json:"capabilities"`
	Hostname            string              `json:"hostname"`
	Label               string              `json:"label"`
	Kernel              string              `json:"kernel"`
	OSName              string              `json:"os_name"`
	UptimeSeconds       int                 `json:"uptime_seconds"`
	CPUMHz              int                 `json:"cpu_mhz"`
	MemTotalMB          int                 `json:"mem_total_mb"`
	MemUsedMB           int                 `json:"mem_used_mb"`
	DiskSummary         string              `json:"disk_summary"`
	ActiveUSBFunctions  []string            `json:"active_usb_functions"`
	DetectedUSBProtocol string              `json:"detected_usb_protocol"`
	UDCState            string              `json:"udc_state"`
	PowerSource         string              `json:"power_source"` // "usb_host" | "power_bank" | "unknown"
	USBIP               string              `json:"usb_ip"`
	WiFiIP              string              `json:"wifi_ip"`
	HotspotFingerprint  string              `json:"hotspot_fingerprint,omitempty"`
	WWANIP              string              `json:"wwan_ip"`
	RxBytesTotal        uint64              `json:"rx_bytes_total"`
	TxBytesTotal        uint64              `json:"tx_bytes_total"`
	WiFiEnabled         bool                `json:"wifi_enabled"`
	WiFiRole            string              `json:"wifi_role"` // "ap" | "sta" | "off"
	ConnectedSTASSID    string              `json:"connected_sta_ssid"`
	WiFiSSID            string              `json:"wifi_ssid"`
	WiFiChannel         int                 `json:"wifi_channel"`
	WiFiClients         []ConnectedClient   `json:"wifi_clients"`
	APN                 string              `json:"apn"`
	ActiveSIMSlot       int                 `json:"active_sim_slot"`
	SupportsSIMSwitch   bool                `json:"supports_sim_switch"`
	HomeSubnets         []string            `json:"home_subnets"`
	HomeRoutingMode     string              `json:"home_routing_mode"` // "split" | "full"
	VPNStatusSummary    string              `json:"vpn_status_summary"`
	ModemState          string              `json:"modem_state"`
	ModemFailedReason   string              `json:"modem_failed_reason"`
	ModemRevision       string              `json:"modem_revision"`
	IMEI                string              `json:"imei"`
	OwnNumber           string              `json:"own_number"`
	ICCID               string              `json:"iccid"`
	IMSI                string              `json:"imsi"`
	SIMOperatorName     string              `json:"sim_operator_name"`
	OperatorName        string              `json:"operator_name"`
	OperatorCode        string              `json:"operator_code,omitempty"`
	RegistrationState   string              `json:"registration_state"`
	AccessTech          string              `json:"access_tech"`
	SignalPercent       int                 `json:"signal_percent"`
	RSRP                float64             `json:"rsrp"`
	RSRQ                float64             `json:"rsrq"`
	SINR                float64             `json:"sinr"`
	RSSI                float64             `json:"rssi"`
	ActiveBand          string              `json:"active_band"`
	EARFCN              int                 `json:"earfcn"`
	PCI                 string              `json:"pci"`
	CellID              string              `json:"cell_id"`
	TAC                 string              `json:"tac"`
	SupportedBands      []string            `json:"supported_bands"`
	CurrentBands        []string            `json:"current_bands"`
	AllowedMode         string              `json:"allowed_mode"`
	DataEnabled         bool                `json:"data_enabled"`
	DataRoaming         bool                `json:"data_roaming"`
	LEDsMuted           bool                `json:"leds_muted"`
	VoiceEmergencyOnly  bool                `json:"voice_emergency_only"`
	HasSoundCard        bool                `json:"has_sound_card"`
	SMSItems            []LiveSMSItem       `json:"sms_items"`
	ActiveCalls         []LiveCallItem      `json:"active_calls"`
	SOCKS5Running       bool                `json:"socks5_running"`
	SOCKS5Port          int                 `json:"socks5_port"`
	SystemTimeUnix      int64               `json:"system_time_unix"`
	FlashGuardEnabled   bool                `json:"flash_guard_enabled"`
	MSSClampingActive   bool                `json:"mss_clamping_active"`
	WebPINConfigured    bool                `json:"web_pin_configured"`
	SSHWeakPasswordWarn bool                `json:"ssh_weak_password_warning"`
	WGInstalled         bool                `json:"wg_installed"`
	WGConfigured        bool                `json:"wg_configured"`
	WGActive            bool                `json:"wg_active"`
	WGEgressMode        string              `json:"wg_egress_mode"` // "off" | "home" | "global"
	HomeDNSServer       string              `json:"home_dns_server"`
	HomeDNSSuffixes     []string            `json:"home_dns_suffixes"`
	MonthlyRxBytes      uint64              `json:"monthly_rx_bytes"`
	MonthlyTxBytes      uint64              `json:"monthly_tx_bytes"`
	TodayRxBytes        uint64              `json:"today_rx_bytes"`
	TodayTxBytes        uint64              `json:"today_tx_bytes"`
	SessionRxBytes      uint64              `json:"session_rx_bytes"`
	SessionTxBytes      uint64              `json:"session_tx_bytes"`
	DailyTraffic        []DailyTrafficEntry `json:"daily_traffic"`
	SMSArchiveCount     int                 `json:"sms_archive_count"`
	WebhookConfigured   bool                `json:"webhook_configured"`
	LPACInstalled       bool                `json:"lpac_installed"`
}
