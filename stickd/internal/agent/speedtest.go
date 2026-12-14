package agent

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"time"
)

type SpeedTestResult struct {
	Region       string  `json:"region"`
	Target       string  `json:"target"`
	LatencyMs    int     `json:"latency_ms"`
	DownloadMbps float64 `json:"download_mbps"`
	Bytes        int64   `json:"bytes"`
	DurationMs   int64   `json:"duration_ms"`
	EgressMode   string  `json:"egress_mode"`
	TestedAt     string  `json:"tested_at"`
}

type speedTarget struct {
	Name  string
	URL   string
	Range string
}

// RunSpeedTest performs a lightweight ~2 MB latency + download throughput probe
// from the stick's own network stack (reflecting current 4G / WireGuard egress).
func (c *Controller) RunSpeedTest(ctx context.Context, region string) (SpeedTestResult, error) {
	reg := strings.ToLower(strings.TrimSpace(region))
	if reg != "global" {
		reg = "cn"
	}

	var targets []speedTarget
	if reg == "global" {
		targets = []speedTarget{
			{Name: "Cloudflare Global", URL: "https://speed.cloudflare.com/__down?bytes=2097152"},
			{Name: "Debian Global CDN", URL: "https://deb.debian.org/debian/ls-lR.gz", Range: "bytes=0-2097151"},
		}
	} else {
		targets = []speedTarget{
			{Name: "阿里云镜像", URL: "https://mirrors.aliyun.com/ubuntu/ls-lR.gz", Range: "bytes=0-2097151"},
			{Name: "清华大学镜像", URL: "https://mirrors.tuna.tsinghua.edu.cn/debian/ls-lR.gz", Range: "bytes=0-2097151"},
		}
	}

	_, _, wgAct := WireGuardState(ctx, c.Runner)
	egress := ReadWireGuardEgressMode(wgAct)

	var lastErr error
	for _, tgt := range targets {
		res, err := probeSpeedTarget(ctx, reg, tgt, egress)
		if err == nil {
			return res, nil
		}
		lastErr = err
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("无可用测速节点")
	}
	return SpeedTestResult{}, fmt.Errorf("测速失败: %v", lastErr)
}

func probeSpeedTarget(parent context.Context, region string, tgt speedTarget, egress string) (SpeedTestResult, error) {
	ctx, cancel := context.WithTimeout(parent, 12*time.Second)
	defer cancel()

	var dialDur time.Duration
	dialer := &net.Dialer{Timeout: 4 * time.Second}
	transport := &http.Transport{
		DialContext: func(dctx context.Context, network, addr string) (net.Conn, error) {
			t0 := time.Now()
			conn, err := dialer.DialContext(dctx, network, addr)
			if err == nil && dialDur == 0 {
				dialDur = time.Since(t0)
			}
			return conn, err
		},
		DisableCompression: true,
		ForceAttemptHTTP2:  true,
	}
	defer transport.CloseIdleConnections()

	client := &http.Client{Transport: transport}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, tgt.URL, nil)
	if err != nil {
		return SpeedTestResult{}, err
	}
	req.Header.Set("User-Agent", "MySticks/"+AgentVersion)
	if tgt.Range != "" {
		req.Header.Set("Range", tgt.Range)
	}

	reqStart := time.Now()
	resp, err := client.Do(req)
	if err != nil {
		return SpeedTestResult{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return SpeedTestResult{}, fmt.Errorf("%s HTTP %d", tgt.Name, resp.StatusCode)
	}

	latency := dialDur
	if latency <= 0 {
		latency = time.Since(reqStart)
	}

	dlStart := time.Now()
	// Cap read to 2.5 MB and 7 seconds to stay light on cellular data
	n, err := io.Copy(io.Discard, io.LimitReader(resp.Body, 2621440))
	if err != nil && n < 65536 {
		return SpeedTestResult{}, err
	}
	dlDur := time.Since(dlStart)
	if dlDur < 10*time.Millisecond {
		dlDur = 10 * time.Millisecond
	}

	mbps := (float64(n) * 8.0) / dlDur.Seconds() / 1_000_000.0
	return SpeedTestResult{
		Region:       region,
		Target:       tgt.Name,
		LatencyMs:    int(latency.Milliseconds()),
		DownloadMbps: float64(int(mbps*10+0.5)) / 10.0,
		Bytes:        n,
		DurationMs:   dlDur.Milliseconds(),
		EgressMode:   egress,
		TestedAt:     time.Now().UTC().Format(time.RFC3339),
	}, nil
}
