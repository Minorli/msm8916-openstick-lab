package agent

import (
	"embed"
	"encoding/json"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

// The console is edited as three files and served as one page, so a phone on a
// weak hotspot link needs a single request.
//
//go:embed web/index.html web/app.css web/app.js
var webFiles embed.FS

var embeddedWebUI = assembleWebUI()

func assembleWebUI() []byte {
	read := func(name string) string {
		b, err := webFiles.ReadFile("web/" + name)
		if err != nil {
			panic(err)
		}
		return string(b)
	}
	page := read("index.html")
	for _, inline := range []struct{ ref, open, body, close string }{
		{`<link rel="stylesheet" href="app.css">`, "<style>\n", read("app.css"), "</style>"},
		{`<script src="app.js"></script>`, "<script>\n", read("app.js"), "</script>"},
	} {
		if strings.Count(page, inline.ref) != 1 {
			panic("web/index.html must reference " + inline.ref + " once")
		}
		page = strings.Replace(page, inline.ref, inline.open+inline.body+inline.close, 1)
	}
	return []byte(page)
}

type Server struct {
	feed        *snapshotFeed
	attempts    pinLimiter
	Collector   *Collector
	Controller  *Controller
	Config      *ConfigStore
	SMS         *SMSStore
	Traffic     *TrafficTracker
	DropzoneDir string
	StartedAt   time.Time
	SOCKS5Port  int
}

func (s *Server) latestSnapshot() StatusSnapshot {
	if s.feed != nil {
		return s.feed.get()
	}
	return StatusSnapshot{}
}

type statusCaptureWriter struct {
	http.ResponseWriter
	status int
}

func (w *statusCaptureWriter) WriteHeader(code int) {
	w.status = code
	w.ResponseWriter.WriteHeader(code)
}

func (s *Server) requestLogMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			next.ServeHTTP(w, r)
			return
		}
		start := time.Now()
		cw := &statusCaptureWriter{ResponseWriter: w, status: http.StatusOK}
		next.ServeHTTP(cw, r)
		log.Printf("[api] %s %s from=%s status=%d dur=%dms", r.Method, r.URL.Path, r.RemoteAddr, cw.status, time.Since(start).Milliseconds())
	})
}

// Shutdown flushes buffered state before the process exits.
func (s *Server) Shutdown() {
	if s.Traffic != nil {
		s.Traffic.Flush()
	}
	if s.Controller != nil {
		s.Controller.timeline.flush()
	}
}

func (s *Server) handleWebUI(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(embeddedWebUI)
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	host, _ := os.Hostname()
	writeJSON(w, http.StatusOK, HealthResponse{
		Status:          "ok",
		AgentVersion:    AgentVersion,
		ProtocolVersion: ProtocolVersion,
		SHA256:          BinarySHA256,
		Hostname:        host,
		UptimeSeconds:   int64(time.Since(s.StartedAt).Seconds()),
		Capabilities:    DefaultCapabilities(),
	})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, map[string]any{"error": msg})
}
