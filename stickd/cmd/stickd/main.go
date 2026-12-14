package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"time"

	"github.com/minorli/msm8916-openstick-lab/stickd/internal/agent"
	"github.com/minorli/msm8916-openstick-lab/stickd/internal/socks5"
)

func computeSelfSHA256() string {
	exe, err := os.Executable()
	if err != nil {
		return "unknown"
	}
	f, err := os.Open(exe)
	if err != nil {
		return "unknown"
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "unknown"
	}
	return hex.EncodeToString(h.Sum(nil))
}

func main() {
	listenAddr := flag.String("listen", ":17917", "HTTP API & Web UI listen address (enforced local subnets only)")
	socksAddr := flag.String("socks-addr", "127.0.0.1:10808", "Built-in SOCKS5 proxy address")
	showVersion := flag.Bool("version", false, "Print agent version JSON and exit")
	selfCheck := flag.Bool("self-check", false, "Verify runtime integrity and exit 0")
	flag.Parse()

	agent.BinarySHA256 = computeSelfSHA256()

	if *showVersion {
		_ = json.NewEncoder(os.Stdout).Encode(map[string]any{
			"agent_version":    agent.AgentVersion,
			"protocol_version": agent.ProtocolVersion,
			"sha256":           agent.BinarySHA256,
			"capabilities":     agent.DefaultCapabilities(),
		})
		return
	}

	if *selfCheck {
		host, _ := os.Hostname()
		if agent.BinarySHA256 == "unknown" || agent.BinarySHA256 == "" {
			fmt.Fprintln(os.Stderr, "self-check failed: unable to compute binary sha256")
			os.Exit(1)
		}
		fmt.Printf("self-check ok: version=%s host=%s sha256=%s\n", agent.AgentVersion, host, agent.BinarySHA256)
		return
	}

	runner := agent.OSRunner{}
	socksServer := socks5.New(*socksAddr)
	ctrl := agent.NewController(runner, socksServer)
	agent.StartPowerBankWatchdog(context.Background(), ctrl)

	srv := &agent.Server{
		Collector:  agent.NewCollector(runner),
		Controller: ctrl,
		StartedAt:  time.Now(),
		SOCKS5Port: 10808,
	}

	httpServer := &http.Server{
		Addr:              *listenAddr,
		Handler:           srv.Handler(),
		ReadHeaderTimeout: 5 * time.Second,
	}

	log.Printf("stickd %s listening on %s (sha256=%s)", agent.AgentVersion, *listenAddr, agent.BinarySHA256[:12])
	if err := httpServer.ListenAndServe(); err != nil {
		log.Fatalf("stickd exited: %v", err)
	}
}
