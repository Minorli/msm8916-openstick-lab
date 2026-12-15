package agent

import (
	"context"
	"errors"
	"fmt"
	"os"
	"strings"
	"time"
)

func (c *Controller) SwitchSIMSlot(ctx context.Context, slot int) error {
	sel := "1"
	sel2 := "0"
	if slot == 2 {
		sel = "0"
		sel2 = "1"
	}
	if _, err := os.Stat("/sys/class/leds/sim:sel/brightness"); err != nil {
		return fmt.Errorf("当前板型未暴露 sim:sel GPIO")
	}
	// The card may already be off; a failed power-off is not fatal.
	_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-off=1")
	var errs []error
	for _, gpio := range []struct{ name, value string }{{"sim:en", "0"}, {"sim:sel", sel}, {"sim:en2", "0"}, {"sim:sel2", sel2}} {
		path := "/sys/class/leds/" + gpio.name + "/brightness"
		if _, err := os.Stat(path); err != nil {
			continue
		}
		if err := os.WriteFile(path, []byte(gpio.value+"\n"), 0o644); err != nil {
			errs = append(errs, fmt.Errorf("写入 %s 失败", gpio.name))
		}
	}
	time.Sleep(300 * time.Millisecond)
	if out, err := c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-on=1"); err != nil {
		errs = append(errs, fmt.Errorf("SIM 上电失败: %s", strings.TrimSpace(out)))
	}
	time.Sleep(1200 * time.Millisecond)
	if out, err := c.Runner.Run(ctx, "systemctl", "restart", "ModemManager"); err != nil {
		errs = append(errs, fmt.Errorf("重启 ModemManager 失败: %s", strings.TrimSpace(out)))
	}
	return errors.Join(errs...)
}

func (c *Controller) SetAPN(ctx context.Context, apn string) error {
	trimmed := strings.TrimSpace(apn)
	if strings.EqualFold(trimmed, "auto") || trimmed == "自动" {
		trimmed = ""
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "modify", "modem", "gsm.apn", trimmed); err != nil {
		return fmt.Errorf("设置 APN 失败: %s", strings.TrimSpace(out))
	}
	return nil
}

func (c *Controller) SetAirplane(ctx context.Context, enabled bool) error {
	c.policyMu.Lock()
	defer c.policyMu.Unlock()
	if err := c.changePolicy(func(p *AgentConfig) { p.AirplaneMode = enabled }); err != nil {
		return err
	}
	return c.applyAirplane(ctx, enabled)
}

func (c *Controller) applyAirplane(ctx context.Context, on bool) error {
	state := "on"
	if on {
		state = "off"
	}
	if _, err := c.Runner.Run(ctx, "nmcli", "radio", "wwan", state); err != nil {
		return fmt.Errorf("设置蜂窝射频失败")
	}
	if on {
		return nil
	}
	_, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--enable")
	return err
}

// SetRadioPolicy locks cellular access mode (e.g. "4g" vs "2g|3g|4g") and/or LTE bands (e.g. ["eutran-1","eutran-3"]).
func (c *Controller) SetRadioPolicy(ctx context.Context, allowedMode string, bands []string) error {
	c.policyMu.Lock()
	defer c.policyMu.Unlock()
	if c.policy().AirplaneMode {
		return fmt.Errorf("请先退出飞行模式")
	}
	mode := strings.TrimSpace(allowedMode)
	if mode != "" {
		args := []string{"-m", "any", "--set-allowed-modes=" + mode}
		if strings.Contains(mode, "|") && strings.Contains(mode, "4g") {
			args = append(args, "--set-preferred-mode=4g")
		}
		if out, err := c.Runner.Run(ctx, "mmcli", args...); err != nil {
			return fmt.Errorf("设置网络制式失败: %s", strings.TrimSpace(out))
		}
	}
	if len(bands) > 0 {
		var cleaned []string
		for _, b := range bands {
			b = strings.TrimSpace(strings.ToLower(b))
			if b == "all" {
				b = "any"
			} else if strings.HasPrefix(b, "b") && len(b) >= 2 {
				b = "eutran-" + strings.TrimPrefix(b, "b")
			}
			if b != "" {
				cleaned = append(cleaned, b)
			}
		}
		if len(cleaned) > 0 {
			if out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--set-current-bands="+strings.Join(cleaned, "|")); err != nil {
				return fmt.Errorf("锁频段失败: %s", strings.TrimSpace(out))
			}
		}
	}
	if (mode != "" || len(bands) > 0) && !c.policy().UserDisabledData {
		time.Sleep(1500 * time.Millisecond)
		_, _ = c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "up", "modem")
	}
	return nil
}

// SoftResetModem wakes a stuck baseband/SIM session via QMI and restarts ModemManager.
func (c *Controller) SoftResetModem(ctx context.Context) error {
	if c.policy().AirplaneMode {
		return fmt.Errorf("请先退出飞行模式")
	}
	_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--dms-set-operating-mode=online")
	_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-off=1")
	time.Sleep(500 * time.Millisecond)
	_, _ = c.Runner.Run(ctx, "qmicli", "-p", "-d", "/dev/wwan0qmi0", "--uim-sim-power-on=1")
	time.Sleep(2500 * time.Millisecond)
	if out, err := c.Runner.Run(ctx, "systemctl", "restart", "ModemManager"); err != nil {
		return fmt.Errorf("重启 ModemManager 失败: %s", strings.TrimSpace(out))
	}
	return nil
}

// SetCellularData connects or disconnects the cellular data bearer without disabling SMS/voice radio.
func (c *Controller) SetCellularData(ctx context.Context, enabled bool) error {
	c.policyMu.Lock()
	defer c.policyMu.Unlock()
	if enabled && c.policy().AirplaneMode {
		return fmt.Errorf("请先退出飞行模式")
	}
	if err := c.changePolicy(func(p *AgentConfig) { p.UserDisabledData = !enabled }); err != nil {
		return err
	}
	return c.applyData(ctx, enabled)
}

func (c *Controller) applyData(ctx context.Context, enabled bool) error {
	auto, action := "no", "down"
	if enabled {
		auto, action = "yes", "up"
	}
	_, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "modify", "modem", "connection.autoconnect", auto)
	if err != nil && enabled {
		return fmt.Errorf("无法启用自动连接")
	}
	_, actErr := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", action, "modem")
	if err != nil {
		return fmt.Errorf("无法保存自动连接策略")
	}
	if actErr != nil {
		if !enabled {
			if out, e := c.Runner.Run(ctx, "nmcli", "-t", "-f", "NAME", "con", "show", "--active"); e == nil && !strings.Contains("\n"+out+"\n", "\nmodem\n") {
				return nil
			}
		}
		return fmt.Errorf("蜂窝连接状态变更失败，等待复查")
	}
	return nil
}

// SetDataRoaming toggles NetworkManager gsm.home-only to allow or block cellular data roaming.
func (c *Controller) SetDataRoaming(ctx context.Context, allowRoaming bool) error {
	homeOnly := "yes"
	if allowRoaming {
		homeOnly = "no"
	}
	if out, err := c.Runner.Run(ctx, "nmcli", "-c", "no", "con", "modify", "modem", "gsm.home-only", homeOnly); err != nil {
		return fmt.Errorf("修改漫游设置失败: %s", strings.TrimSpace(out))
	}
	return c.changePolicy(func(p *AgentConfig) { p.Roaming = &allowRoaming })
}
