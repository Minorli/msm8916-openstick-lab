package agent

import (
	"context"
	"fmt"
	"regexp"
	"strings"
	"unicode/utf8"
)

var phoneNumberRule = regexp.MustCompile(`^\+?[0-9]{3,20}$`)

// NormalizePhoneNumber drops common separators and accepts only digits with an
// optional leading plus sign.
func NormalizePhoneNumber(number string) (string, error) {
	clean := strings.Map(func(r rune) rune {
		switch r {
		case ' ', '-', '(', ')', '.':
			return -1
		}
		return r
	}, strings.TrimSpace(number))
	if !phoneNumberRule.MatchString(clean) {
		return "", fmt.Errorf("号码格式无效，仅支持数字和开头的 +")
	}
	return clean, nil
}

// smsProperties quotes the text for ModemManager's key-value parser, which
// accepts either quote character but has no escapes. The text is never altered.
func smsProperties(number, text string) (string, error) {
	quote := "'"
	if strings.Contains(text, "'") {
		if strings.Contains(text, `"`) {
			return "", fmt.Errorf("短信不能同时包含单引号和双引号，请删去其中一种")
		}
		quote = `"`
	}
	return "text=" + quote + text + quote + ",number='" + number + "'", nil
}

// SendSMS returns a definite error when nothing could have been sent, so the
// caller may safely retry. Errors after the send command are left uncertain.
func (c *Controller) SendSMS(ctx context.Context, number, text string) (string, error) {
	cleanNum, err := NormalizePhoneNumber(number)
	if err != nil {
		return "", definite(err)
	}
	cleanText := strings.TrimSpace(text)
	if cleanText == "" || utf8.RuneCountInString(cleanText) > 1000 {
		return "", definite(fmt.Errorf("短信内容需为 1~1000 字"))
	}
	props, err := smsProperties(cleanNum, cleanText)
	if err != nil {
		return "", definite(err)
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-create-sms="+props)
	if err != nil {
		return "", definite(fmt.Errorf("创建短信失败: %s", strings.TrimSpace(out)))
	}
	m := smsIDRegex.FindStringSubmatch(out)
	if len(m) < 2 {
		return "", definite(fmt.Errorf("无法解析短信 ID: %s", strings.TrimSpace(out)))
	}
	if out2, err := c.Runner.Run(ctx, "mmcli", "-s", m[1], "--send"); err != nil {
		return "", fmt.Errorf("发送短信失败: %s", strings.TrimSpace(out2))
	}
	return m[1], nil
}

func (c *Controller) DeleteModemSMS(ctx context.Context, id string) error {
	id = strings.TrimSpace(id)
	if id == "" {
		return nil
	}
	_, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-delete-sms="+id)
	return err
}

func (c *Controller) DialCall(ctx context.Context, number string) (string, error) {
	var b strings.Builder
	for _, r := range number {
		if (r >= '0' && r <= '9') || r == '+' || r == '*' || r == '#' {
			b.WriteRune(r)
		}
	}
	safeNum := b.String()
	if safeNum == "" {
		return "", definite(fmt.Errorf("无效号码"))
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-create-call=number="+safeNum)
	if err != nil {
		return "", definite(fmt.Errorf("创建呼叫失败: %s", strings.TrimSpace(out)))
	}
	m := callIDRegex.FindStringSubmatch(out)
	if len(m) < 2 {
		return "", definite(fmt.Errorf("无法解析呼叫 ID: %s", strings.TrimSpace(out)))
	}
	if out2, err := c.Runner.Run(ctx, "mmcli", "-o", m[1], "--start"); err != nil {
		return "", fmt.Errorf("发起呼叫失败: %s", strings.TrimSpace(out2))
	}
	return m[1], nil
}

func (c *Controller) AcceptCall(ctx context.Context, id string) error {
	id = strings.TrimSpace(id)
	if id == "" {
		return fmt.Errorf("缺少呼叫 ID")
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-o", id, "--accept")
	if err != nil {
		return fmt.Errorf("接听失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) HangupCall(ctx context.Context, id string) error {
	id = strings.TrimSpace(id)
	if id == "" {
		out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-hangup-all")
		if err != nil {
			return fmt.Errorf("挂断失败: %s", strings.TrimSpace(out))
		}
		return nil
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-o", id, "--hangup")
	if err != nil {
		return fmt.Errorf("挂断失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) SendDTMF(ctx context.Context, id, dtmf string) error {
	id = strings.TrimSpace(id)
	dtmf = strings.TrimSpace(dtmf)
	if id == "" || dtmf == "" {
		return fmt.Errorf("缺少呼叫 ID 或按键")
	}
	out, err := c.Runner.Run(ctx, "mmcli", "-o", id, "--send-dtmf="+dtmf)
	if err != nil {
		return fmt.Errorf("发送按键音失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) ClearTerminatedCalls(ctx context.Context) error {
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-list-calls")
	if err != nil {
		return nil
	}
	for _, line := range nonEmptyLines(out) {
		if strings.Contains(line, "(terminated)") {
			if m := callIDRegex.FindStringSubmatch(line); len(m) >= 2 {
				_, _ = c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-delete-call="+m[1])
			}
		}
	}
	return nil
}
