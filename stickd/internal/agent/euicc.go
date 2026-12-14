package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"strings"
)

// EUICCInfo reports lpac availability and consumer eSIM (SGP.22) chip/profile status over QMI UIM 1.36.
type EUICCInfo struct {
	LPACInstalled bool            `json:"lpac_installed"`
	LPACPath      string          `json:"lpac_path,omitempty"`
	QMIReady      bool            `json:"qmi_ready"`
	ChipInfo      json.RawMessage `json:"chip_info,omitempty"`
	Profiles      json.RawMessage `json:"profiles,omitempty"`
	Message       string          `json:"message"`
}

func FindLPAC() string {
	for _, p := range []string{"/opt/mysticks/bin/lpac", "/usr/local/bin/lpac", "/usr/bin/lpac"} {
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p
		}
	}
	if p, err := exec.LookPath("lpac"); err == nil {
		return p
	}
	return ""
}

func (c *Controller) runLPAC(ctx context.Context, args ...string) (string, error) {
	bin := FindLPAC()
	if bin == "" {
		return "", fmt.Errorf("未安装 lpac（请将 arm64 版 lpac 放入 /opt/mysticks/bin/lpac）")
	}
	cmd := exec.CommandContext(ctx, bin, args...)
	cmd.Env = append(os.Environ(),
		"LPAC_APDU=qmi",
		"LPAC_APDU_QMI_DEVICE=/dev/wwan0qmi0",
	)
	out, err := cmd.CombinedOutput()
	return strings.TrimSpace(string(out)), err
}

func (c *Controller) GetEUICCInfo(ctx context.Context) EUICCInfo {
	_, qmiErr := os.Stat("/dev/wwan0qmi0")
	info := EUICCInfo{
		QMIReady: qmiErr == nil,
	}
	bin := FindLPAC()
	if bin == "" {
		info.Message = "基带 QMI UIM 1.36 已就绪；插入消费级 eUICC 实体卡（如 9eSIM/ESTKme）并放入 arm64 版 lpac 即可读写 eSIM。"
		return info
	}
	info.LPACInstalled = true
	info.LPACPath = bin
	if chipOut, err := c.runLPAC(ctx, "chip", "info"); err == nil && json.Valid([]byte(chipOut)) {
		info.ChipInfo = json.RawMessage(chipOut)
	}
	if profOut, err := c.runLPAC(ctx, "profile", "list"); err == nil && json.Valid([]byte(profOut)) {
		info.Profiles = json.RawMessage(profOut)
		info.Message = "已通过 QMI 后端读取 eUICC Profile 列表"
	} else {
		info.Message = "已检测到 lpac，当前卡槽未检测到可写 eUICC 芯片（请确认已切至外置卡槽并插入 9eSIM/ESTKme）"
	}
	return info
}

func (c *Controller) DownloadEUICCProfile(ctx context.Context, activationCode string) (string, error) {
	code := strings.TrimSpace(activationCode)
	if !strings.HasPrefix(code, "LPA:1$") {
		return "", fmt.Errorf("激活码格式必须以 LPA:1$ 开头")
	}
	parts := strings.Split(code, "$")
	if len(parts) < 3 || parts[1] == "" || parts[2] == "" {
		return "", fmt.Errorf("无效的 LPA 激活码格式")
	}
	args := []string{"profile", "download", "-s", parts[1], "-m", parts[2]}
	if len(parts) >= 5 && parts[4] != "" {
		args = append(args, "-c", parts[4])
	}
	return c.runLPAC(ctx, args...)
}

func (c *Controller) ManageEUICCProfile(ctx context.Context, action, iccid string) (string, error) {
	switch action {
	case "enable", "disable", "delete":
		return c.runLPAC(ctx, "profile", action, strings.TrimSpace(iccid))
	default:
		return "", fmt.Errorf("不支持的操作: %s", action)
	}
}
