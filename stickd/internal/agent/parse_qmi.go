package agent

import (
	"regexp"
	"strconv"
	"strings"
)

var (
	qmiRxBytesRe = regexp.MustCompile(`RX bytes OK:\s*(\d+)`)
	qmiTxBytesRe = regexp.MustCompile(`TX bytes OK:\s*(\d+)`)
	qmiEARFCNRe  = regexp.MustCompile(`EUTRA Absolute RF Channel Number:\s*'(\d+)'(?:\s*\(([^)]+)\))?`)
	qmiBandNumRe = regexp.MustCompile(`band\s+(\d+)(?::\s*([0-9]+))?`)
	qmiSingleQRe = regexp.MustCompile(`'([^']+)'`)
)

func ParseQMIWDSPacketStats(raw string) (rxBytes, txBytes uint64, ok bool) {
	mr := qmiRxBytesRe.FindStringSubmatch(raw)
	mt := qmiTxBytesRe.FindStringSubmatch(raw)
	if len(mr) < 2 || len(mt) < 2 {
		return 0, 0, false
	}
	rx, err1 := strconv.ParseUint(mr[1], 10, 64)
	tx, err2 := strconv.ParseUint(mt[1], 10, 64)
	if err1 != nil || err2 != nil {
		return 0, 0, false
	}
	return rx, tx, true
}

func ParseQMICellInfo(raw string) (activeBand string, earfcn int, pci, cellID, tac string, rsrp, rsrq, rssi float64) {
	inCell0 := false
	for _, line := range nonEmptyLines(raw) {
		if strings.HasPrefix(line, "Cell [0]:") {
			inCell0 = true
			continue
		}
		if strings.HasPrefix(line, "Cell [1]:") || strings.HasPrefix(line, "Interfrequency") || strings.HasPrefix(line, "LTE Info Neighboring") {
			inCell0 = false
		}
		switch {
		case strings.HasPrefix(line, "Tracking Area Code:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				tac = m[1]
			}
		case strings.HasPrefix(line, "Global Cell ID:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				cellID = m[1]
			}
		case strings.HasPrefix(line, "Serving Cell ID:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				pci = m[1]
			}
		case strings.HasPrefix(line, "EUTRA Absolute RF Channel Number:"):
			if m := qmiEARFCNRe.FindStringSubmatch(line); len(m) >= 2 {
				earfcn, _ = strconv.Atoi(m[1])
				if len(m) >= 3 && m[2] != "" {
					if bm := qmiBandNumRe.FindStringSubmatch(strings.ToLower(m[2])); len(bm) >= 2 {
						if len(bm) >= 3 && bm[2] != "" {
							activeBand = "Band " + bm[1] + " (" + bm[2] + " MHz)"
						} else {
							activeBand = "Band " + bm[1]
						}
					} else {
						activeBand = m[2]
					}
				}
			}
		case inCell0 && strings.HasPrefix(line, "RSRP:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				rsrp, _ = strconv.ParseFloat(m[1], 64)
			}
		case inCell0 && strings.HasPrefix(line, "RSRQ:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				rsrq, _ = strconv.ParseFloat(m[1], 64)
			}
		case inCell0 && strings.HasPrefix(line, "RSSI:"):
			if m := qmiSingleQRe.FindStringSubmatch(line); len(m) >= 2 {
				rssi, _ = strconv.ParseFloat(m[1], 64)
			}
		}
	}
	return
}
