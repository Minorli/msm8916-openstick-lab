package agent

import (
	"net/http"
	"strings"
)

// routePolicy is the single source of access rules for one path. The access,
// PIN and command gates all read it, so a new route cannot be half-registered.
type routePolicy struct {
	Read        bool // GET is served; other API paths answer GET with 405
	MacOnly     bool // loopback only: the paired Mac through the ADB forward
	PlanOnly    bool // non-loopback clients must change this through /network/trial
	DuringTrial bool // POST may run while a network trial awaits confirmation
	Public      bool // no PIN or device token required
	NoLock      bool // POST skips the device check and the command lock
	RawBody     bool // POST streams binary/file payload without 64KB JSON gate or c.ops lock
}

type route struct {
	path    string
	handler func(*Server, http.ResponseWriter, *http.Request)
	policy  routePolicy
}

var (
	read        = routePolicy{Read: true}
	command     = routePolicy{}
	trialSafe   = routePolicy{DuringTrial: true}
	planCommand = routePolicy{PlanOnly: true}
)

var routeTable = []route{
	{"/", (*Server).handleWebUI, routePolicy{Read: true, Public: true}},
	{"/healthz", (*Server).handleHealth, routePolicy{Read: true, Public: true}},
	{"/api/v1/version", (*Server).handleHealth, routePolicy{Read: true, Public: true}},
	{"/api/v1/auth/verify", (*Server).handleAuthVerify, routePolicy{Public: true, NoLock: true}},
	{"/api/v1/auth/pin", (*Server).handleAuthPIN, routePolicy{Read: true, MacOnly: true}},
	{"/api/v1/auth/token", (*Server).handleAuthToken, routePolicy{MacOnly: true, DuringTrial: true}},

	{"/api/v1/status", (*Server).handleStatus, read},
	{"/api/v1/preflight", (*Server).handlePreflight, read},
	{"/api/v1/diagnostics", (*Server).handleDiagnostics, read},
	{"/api/v1/logs", (*Server).handleSystemLogs, routePolicy{Read: true, MacOnly: true}},

	{"/api/v1/network/trial", (*Server).handleTrial, trialSafe},
	{"/api/v1/network/speedtest", (*Server).handleSpeedTest, command},
	{"/api/v1/work-mode", (*Server).handleWorkMode, planCommand},
	{"/api/v1/wifi/hotspot", (*Server).handleHotspot, planCommand},
	{"/api/v1/wifi/connect", (*Server).handleWiFiConnect, planCommand},
	{"/api/v1/wifi/scan", (*Server).handleWiFiScan, command},
	{"/api/v1/routes/home", (*Server).handleHomeRoutes, planCommand},
	{"/api/v1/vpn/wireguard", (*Server).handleWireGuard, routePolicy{Read: true, MacOnly: true, PlanOnly: true}},
	{"/api/v1/usb/protocol", (*Server).handleUSBProtocol, routePolicy{MacOnly: true}},
	{"/api/v1/socks5", (*Server).handleSOCKS5, command},

	{"/api/v1/modem/apn", (*Server).handleAPN, command},
	{"/api/v1/modem/airplane", (*Server).handleAirplane, command},
	{"/api/v1/modem/data", (*Server).handleCellularData, command},
	{"/api/v1/modem/roaming", (*Server).handleDataRoaming, command},
	{"/api/v1/modem/radio", (*Server).handleRadioPolicy, command},
	{"/api/v1/modem/reset", (*Server).handleModemReset, command},
	{"/api/v1/sim/switch", (*Server).handleSIMSwitch, command},
	{"/api/v1/euicc/info", (*Server).handleEUICCInfo, routePolicy{Read: true, MacOnly: true}},
	{"/api/v1/euicc/download", (*Server).handleEUICCDownload, routePolicy{MacOnly: true}},
	{"/api/v1/euicc/profile", (*Server).handleEUICCProfile, routePolicy{MacOnly: true}},

	{"/api/v1/sms/send", (*Server).handleSendSMS, trialSafe},
	{"/api/v1/sms/delete", (*Server).handleDeleteSMS, trialSafe},
	{"/api/v1/sms/archive", (*Server).handleSMSArchive, read},
	{"/api/v1/sms/webhook", (*Server).handleSMSWebhook, routePolicy{Read: true, MacOnly: true, DuringTrial: true}},
	{"/api/v1/voice/dial", (*Server).handleVoiceDial, command},
	{"/api/v1/voice/accept", (*Server).handleVoiceAccept, trialSafe},
	{"/api/v1/voice/hangup", (*Server).handleVoiceHangup, trialSafe},
	{"/api/v1/voice/dtmf", (*Server).handleVoiceDTMF, trialSafe},
	{"/api/v1/voice/clear", (*Server).handleVoiceClear, trialSafe},

	{"/api/v1/system/time", (*Server).handleSystemTime, command},
	{"/api/v1/system/flash-guard", (*Server).handleFlashGuard, command},
	{"/api/v1/system/leds", (*Server).handleLEDs, trialSafe},
	{"/api/v1/system/reboot", (*Server).handleReboot, command},
	{"/api/v1/traffic/reset", (*Server).handleTrafficReset, trialSafe},

	{"/api/v1/lab/cell-location", (*Server).handleLabCellLocation, routePolicy{Read: true, MacOnly: true}},
	{"/api/v1/lab/usb-gadget", (*Server).handleLabUSBGadget, routePolicy{MacOnly: true}},
	{"/api/v1/lab/usb-drive/rebuild", (*Server).handleLabUSBDriveRebuild, routePolicy{MacOnly: true}},
	{"/api/v1/lab/hid/jiggle", (*Server).handleLabHIDJiggle, routePolicy{MacOnly: true, DuringTrial: true}},
	{"/api/v1/lab/hid/jiggler", (*Server).handleLabHIDJiggler, routePolicy{MacOnly: true, DuringTrial: true}},
	{"/api/v1/lab/hid/type", (*Server).handleLabHIDType, routePolicy{MacOnly: true, DuringTrial: true}},
	{"/api/v1/lab/ttl", (*Server).handleLabTTL, routePolicy{MacOnly: true, DuringTrial: true}},
	{"/api/v1/lab/hotspot-guard", (*Server).handleLabHotspotGuard, routePolicy{MacOnly: true, DuringTrial: true}},
	{"/api/v1/lab/smart-heal", (*Server).handleLabSmartHeal, routePolicy{MacOnly: true, DuringTrial: true}},
	{"/api/v1/lab/sms-commands", (*Server).handleLabSMSCommands, routePolicy{Read: true, MacOnly: true, DuringTrial: true}},
	{"/api/v1/files", (*Server).handleFilesList, read},
	{"/api/v1/files/upload", (*Server).handleFilesUpload, routePolicy{DuringTrial: true, RawBody: true}},
	{"/api/v1/files/download", (*Server).handleFilesDownload, read},
	{"/api/v1/files/delete", (*Server).handleFilesDelete, trialSafe},
}

var routePolicies = func() map[string]routePolicy {
	m := make(map[string]routePolicy, len(routeTable))
	for _, r := range routeTable {
		m[r.path] = r.policy
	}
	return m
}()

// policyFor returns the zero policy for unknown paths: no GET, no exemptions.
// Unknown eSIM paths stay Mac-only, as the eSIM tool may gain sub-commands.
func policyFor(path string) routePolicy {
	if p, ok := routePolicies[path]; ok {
		return p
	}
	return routePolicy{MacOnly: strings.HasPrefix(path, "/api/v1/euicc/")}
}

func (s *Server) routes() *http.ServeMux {
	mux := http.NewServeMux()
	for _, rt := range routeTable {
		h := rt.handler
		mux.HandleFunc(rt.path, func(w http.ResponseWriter, r *http.Request) { h(s, w, r) })
	}
	return mux
}

func (s *Server) Handler() http.Handler {
	return s.access(s.requestLogMiddleware(s.pinAuthMiddleware(s.commandGate(s.routes()))))
}
