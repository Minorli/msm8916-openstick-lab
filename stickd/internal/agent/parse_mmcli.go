package agent

import (
	"encoding/json"
	"regexp"
	"strconv"
	"strings"
)

var (
	smsIDRegex  = regexp.MustCompile(`/SMS/(\d+)`)
	callIDRegex = regexp.MustCompile(`/Call/(\d+)`)
)

// ParseMMCLISMSJSON parses `mmcli --sms=<id> -J` cleanly (preserving multi-line UTF-8 text and ISO-8601 timestamps).
func ParseMMCLISMSJSON(id, raw string) (LiveSMSItem, bool) {
	var wrapper struct {
		SMS struct {
			Content struct {
				Number string `json:"number"`
				Text   string `json:"text"`
			} `json:"content"`
			Properties struct {
				State     string `json:"state"`
				Timestamp string `json:"timestamp"`
				PDUType   string `json:"pdu-type"`
			} `json:"properties"`
		} `json:"sms"`
	}
	if err := json.Unmarshal([]byte(raw), &wrapper); err != nil {
		return LiveSMSItem{}, false
	}
	text := strings.TrimSpace(wrapper.SMS.Content.Text)
	if text == "" || text == "--" {
		return LiveSMSItem{}, false
	}
	num := strings.TrimSpace(wrapper.SMS.Content.Number)
	if num == "" || num == "--" {
		num = "未知"
	}
	state := strings.TrimSpace(wrapper.SMS.Properties.State)
	if state == "" || state == "--" {
		if strings.EqualFold(wrapper.SMS.Properties.PDUType, "submit") {
			state = "sent"
		} else {
			state = "received"
		}
	}
	ts := strings.TrimSpace(wrapper.SMS.Properties.Timestamp)
	if ts == "--" {
		ts = ""
	}
	return LiveSMSItem{
		ID:        id,
		Number:    num,
		Text:      text,
		Timestamp: ts,
		State:     state,
	}, true
}

// ParseMMCLICallJSON parses `mmcli -o <id> -J` into a structured LiveCallItem.
func ParseMMCLICallJSON(id, raw string) (LiveCallItem, bool) {
	var wrapper struct {
		Call struct {
			Properties struct {
				Number      string `json:"number"`
				Direction   string `json:"direction"`
				State       string `json:"state"`
				StateReason string `json:"state-reason"`
				AudioPort   string `json:"audio-port"`
			} `json:"properties"`
		} `json:"call"`
	}
	if err := json.Unmarshal([]byte(raw), &wrapper); err != nil {
		return LiveCallItem{}, false
	}
	clean := func(s string) string {
		s = strings.TrimSpace(s)
		if s == "--" {
			return ""
		}
		return s
	}
	item := LiveCallItem{
		ID:          id,
		Number:      clean(wrapper.Call.Properties.Number),
		Direction:   clean(wrapper.Call.Properties.Direction),
		State:       clean(wrapper.Call.Properties.State),
		StateReason: clean(wrapper.Call.Properties.StateReason),
		AudioPort:   clean(wrapper.Call.Properties.AudioPort),
	}
	if item.State == "" && item.Number == "" {
		return LiveCallItem{}, false
	}
	if item.Number == "" {
		item.Number = "未知号码"
	}
	return item, true
}

func parseModemKV(raw string, snap *StatusSnapshot) string {
	seenBands := map[string]bool{}
	seenCurBands := map[string]bool{}
	simPath := ""
	for _, line := range nonEmptyLines(raw) {
		idx := strings.IndexByte(line, ':')
		if idx < 0 {
			continue
		}
		k := strings.TrimSpace(line[:idx])
		v := strings.TrimSpace(line[idx+1:])
		if v == "" || v == "--" {
			continue
		}
		switch {
		case k == "modem.generic.state":
			snap.ModemState = v
		case k == "modem.generic.state-failed-reason":
			snap.ModemFailedReason = v
		case k == "modem.generic.revision":
			snap.ModemRevision = strings.SplitN(v, "  ", 2)[0]
		case k == "modem.generic.equipment-identifier":
			snap.IMEI = v
		case k == "modem.generic.own-numbers.value[1]":
			snap.OwnNumber = v
		case k == "modem.generic.sim":
			simPath = v
		case k == "modem.generic.current-modes":
			snap.AllowedMode = v
		case k == "modem.3gpp.operator-name":
			snap.OperatorName = v
		case k == "modem.3gpp.operator-code":
			snap.OperatorCode = v
		case k == "modem.3gpp.registration-state":
			snap.RegistrationState = v
		case strings.HasPrefix(k, "modem.generic.access-technologies.value"):
			snap.AccessTech = strings.ToUpper(v)
		case k == "modem.generic.signal-quality.value":
			snap.SignalPercent, _ = strconv.Atoi(v)
		case strings.HasPrefix(k, "modem.generic.supported-bands.value") && strings.HasPrefix(v, "eutran-"):
			b := "B" + strings.TrimPrefix(v, "eutran-")
			if !seenBands[b] {
				seenBands[b] = true
				snap.SupportedBands = append(snap.SupportedBands, b)
			}
		case strings.HasPrefix(k, "modem.generic.current-bands.value") && strings.HasPrefix(v, "eutran-"):
			if !seenCurBands[v] {
				seenCurBands[v] = true
				snap.CurrentBands = append(snap.CurrentBands, v)
			}
		}
	}
	return simPath
}

func ParseMMCLISIMKV(raw string, snap *StatusSnapshot) {
	for _, line := range nonEmptyLines(raw) {
		idx := strings.IndexByte(line, ':')
		if idx < 0 {
			continue
		}
		k := strings.TrimSpace(line[:idx])
		v := strings.TrimSpace(line[idx+1:])
		if v == "" || v == "--" {
			continue
		}
		switch k {
		case "sim.properties.iccid":
			snap.ICCID = v
		case "sim.properties.imsi":
			snap.IMSI = v
		case "sim.properties.operator-name":
			snap.SIMOperatorName = v
		}
	}
}

func ParseMMCLISignalKV(raw string, snap *StatusSnapshot) {
	for _, line := range nonEmptyLines(raw) {
		idx := strings.IndexByte(line, ':')
		if idx < 0 {
			continue
		}
		k := strings.TrimSpace(line[:idx])
		v := strings.TrimSpace(line[idx+1:])
		if v == "" || v == "--" {
			continue
		}
		f, err := strconv.ParseFloat(v, 64)
		if err != nil {
			continue
		}
		switch k {
		case "modem.signal.lte.rsrp":
			snap.RSRP = f
		case "modem.signal.lte.rsrq":
			snap.RSRQ = f
		case "modem.signal.lte.snr":
			snap.SINR = f
		case "modem.signal.lte.rssi":
			snap.RSSI = f
		}
	}
}
