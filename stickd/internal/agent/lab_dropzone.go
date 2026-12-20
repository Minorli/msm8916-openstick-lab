package agent

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
	"time"
)

const (
	defaultDropzoneDir  = "/var/lib/mysticks/dropzone"
	maxDropzoneFileSize = 512 * 1024 * 1024 // 512 MiB per file
)

type DropzoneFile struct {
	Name    string `json:"name"`
	Size    int64  `json:"size"`
	ModTime int64  `json:"mod_time"`
}

type DropzoneList struct {
	Files      []DropzoneFile `json:"files"`
	TotalBytes uint64         `json:"total_bytes"`
	FreeBytes  uint64         `json:"free_bytes"`
}

func (s *Server) dropzonePath() string {
	if s.DropzoneDir != "" {
		return s.DropzoneDir
	}
	return defaultDropzoneDir
}

// SanitizeDropName rejects path traversal, empty names, control chars, and overly long filenames.
func SanitizeDropName(raw string) (string, error) {
	name := strings.TrimSpace(raw)
	if name == "" {
		return "", fmt.Errorf("文件名不能为空")
	}
	if strings.ContainsAny(name, "/\\\x00") || name == "." || name == ".." || strings.HasPrefix(name, ".") {
		return "", fmt.Errorf("文件名包含非法字符")
	}
	for _, r := range name {
		if r < 0x20 || r == 0x7F {
			return "", fmt.Errorf("文件名包含控制字符")
		}
	}
	if len(name) > 180 {
		return "", fmt.Errorf("文件名过长")
	}
	return name, nil
}

func readDropzoneSummary(dir string) (count int, total uint64, free uint64, files []DropzoneFile) {
	files = []DropzoneFile{}
	entries, err := os.ReadDir(dir)
	if err == nil {
		for _, e := range entries {
			if e.IsDir() || strings.HasPrefix(e.Name(), ".") || strings.HasSuffix(e.Name(), ".uploading") {
				continue
			}
			info, err := e.Info()
			if err != nil {
				continue
			}
			files = append(files, DropzoneFile{
				Name:    e.Name(),
				Size:    info.Size(),
				ModTime: info.ModTime().Unix(),
			})
			total += uint64(info.Size())
		}
	}
	sort.Slice(files, func(i, j int) bool { return files[i].ModTime > files[j].ModTime })
	var st syscall.Statfs_t
	target := dir
	if _, err := os.Stat(target); err != nil {
		target = filepath.Dir(target)
	}
	if err := syscall.Statfs(target, &st); err == nil {
		free = uint64(st.Bavail) * uint64(st.Bsize)
	}
	return len(files), total, free, files
}

func (s *Server) handleFilesList(w http.ResponseWriter, r *http.Request) {
	_, total, free, files := readDropzoneSummary(s.dropzonePath())
	writeJSON(w, http.StatusOK, DropzoneList{
		Files:      files,
		TotalBytes: total,
		FreeBytes:  free,
	})
}

func (s *Server) handleFilesUpload(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	name, err := SanitizeDropName(r.URL.Query().Get("name"))
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	dir := s.dropzonePath()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	expected := uint64(0)
	if r.ContentLength > 0 {
		if r.ContentLength > maxDropzoneFileSize {
			writeError(w, http.StatusRequestEntityTooLarge, "单文件上限 512 MB")
			return
		}
		expected = uint64(r.ContentLength)
	}
	if err := checkDiskFreeHeadroom(dir, expected); err != nil {
		writeError(w, http.StatusInsufficientStorage, err.Error())
		return
	}

	// Lift ReadDeadline dynamically for large LAN streaming uploads (32 KB buffer keeps RAM flat under 64 MB cap).
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Now().Add(10 * time.Minute))

	tmpPath := filepath.Join(dir, fmt.Sprintf(".%s.%d.uploading", name, time.Now().UnixNano()))
	f, err := os.OpenFile(tmpPath, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
	if err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	cleanup := true
	defer func() {
		_ = f.Close()
		if cleanup {
			_ = os.Remove(tmpPath)
		}
	}()

	buf := make([]byte, 32*1024)
	n, err := io.CopyBuffer(f, io.LimitReader(r.Body, maxDropzoneFileSize+1), buf)
	if err != nil {
		writeError(w, http.StatusBadRequest, "上传中断: "+err.Error())
		return
	}
	if n > maxDropzoneFileSize {
		writeError(w, http.StatusRequestEntityTooLarge, "单文件上限 512 MB")
		return
	}
	if err := f.Sync(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	if err := f.Close(); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	dst := filepath.Join(dir, name)
	if err := os.Rename(tmpPath, dst); err != nil {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	cleanup = false
	if s.Controller != nil {
		s.Controller.timeline.add(fmt.Sprintf("零流量快传：已存入 %s (%.1f MB)", name, float64(n)/(1024*1024)))
	}
	s.kick()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "name": name, "size": n})
}

func (s *Server) handleFilesDownload(w http.ResponseWriter, r *http.Request) {
	name, err := SanitizeDropName(r.URL.Query().Get("name"))
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	full := filepath.Join(s.dropzonePath(), name)
	info, err := os.Stat(full)
	if err != nil || info.IsDir() {
		writeError(w, http.StatusNotFound, "文件不存在")
		return
	}
	rc := http.NewResponseController(w)
	_ = rc.SetWriteDeadline(time.Now().Add(10 * time.Minute))
	w.Header().Set("Content-Disposition", fmt.Sprintf("attachment; filename*=UTF-8''%s", url.PathEscape(name)))
	http.ServeFile(w, r, full)
}

func (s *Server) handleFilesDelete(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		writeError(w, http.StatusMethodNotAllowed, "POST required")
		return
	}
	var req struct {
		Name string `json:"name"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	name, err := SanitizeDropName(req.Name)
	if err != nil {
		writeError(w, http.StatusBadRequest, err.Error())
		return
	}
	full := filepath.Join(s.dropzonePath(), name)
	if err := os.Remove(full); err != nil && !os.IsNotExist(err) {
		writeError(w, http.StatusInternalServerError, err.Error())
		return
	}
	s.kick()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true, "name": name})
}
