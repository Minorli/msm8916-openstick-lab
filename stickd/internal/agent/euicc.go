package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"regexp"
	"strings"
)

var (
	smdpRule  = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9.-]{0,252}(:[0-9]{1,5})?$`)
	iccidRule = regexp.MustCompile(`^[0-9A-Fa-f]{18,22}$`)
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

// EUICCDownloadArgs builds lpac arguments from an SGP.22 activation code:
// LPA:1$<SM-DP+>$<MatchingID>[$<OID>[$<ConfirmationCodeRequired>]].
// The fifth field is only a flag. The code itself comes from the operator.
func EUICCDownloadArgs(activationCode, confirmationCode string) ([]string, error) {
	code := strings.TrimSpace(activationCode)
	if !strings.HasPrefix(code, "LPA:1$") {
		return nil, fmt.Errorf("激活码格式必须以 LPA:1$ 开头")
	}
	parts := strings.Split(code, "$")
	if len(parts) < 3 || len(parts) > 5 || !smdpRule.MatchString(parts[1]) || parts[2] == "" || strings.HasPrefix(parts[2], "-") {
		return nil, fmt.Errorf("无效的 LPA 激活码格式")
	}
	args := []string{"profile", "download", "-s", parts[1], "-m", parts[2]}
	confirm := strings.TrimSpace(confirmationCode)
	if len(parts) == 5 && parts[4] == "1" && confirm == "" {
		return nil, fmt.Errorf("该配置需要运营商提供的确认码")
	}
	if confirm != "" {
		if len(confirm) > 64 || strings.HasPrefix(confirm, "-") || strings.ContainsAny(confirm, "\x00\r\n") {
			return nil, fmt.Errorf("确认码格式无效")
		}
		args = append(args, "-c", confirm)
	}
	return args, nil
}

func (c *Controller) DownloadEUICCProfile(ctx context.Context, activationCode, confirmationCode string) (string, error) {
	args, err := EUICCDownloadArgs(activationCode, confirmationCode)
	if err != nil {
		return "", err
	}
	return c.runLPAC(ctx, args...)
}

func (c *Controller) ManageEUICCProfile(ctx context.Context, action, iccid string) (string, error) {
	switch action {
	case "enable", "disable", "delete":
		id := strings.TrimSpace(iccid)
		if !iccidRule.MatchString(id) {
			return "", fmt.Errorf("ICCID 格式无效")
		}
		return c.runLPAC(ctx, "profile", action, id)
	default:
		return "", fmt.Errorf("不支持的操作: %s", action)
	}
}
