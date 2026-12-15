package agent

import (
	"context"
	"strings"
	"testing"
	"time"
)

func TestWarmCollectSpawnsOnlyFastTier(t *testing.T) {
	count := 0
	run := reviewRunner(func(_ context.Context, n string, a ...string) (string, error) {
		count++
		line := strings.Join(a, " ")
		switch {
		case n == "mmcli" && line == "-m any -K":
			return "modem.generic.state : connected\nmodem.generic.sim : /SIM/1", nil
		case n == "mmcli" && strings.HasPrefix(line, "-i "):
			return "sim.properties.iccid : 8986", nil
		case n == "wg":
			return "home", nil
		}
		return "", nil
	})
	c := NewCollector(run)
	cold := c.Collect(context.Background(), false, 10808)
	coldCount := count
	count = 0
	warm := c.Collect(context.Background(), false, 10808)
	if warm.ICCID != "8986" || warm.ICCID != cold.ICCID || !warm.WGActive {
		t.Fatal("cached SIM or tunnel state lost")
	}
	// ip, qmi stats, nmcli dev, wg show, mmcli -K, signal, cell info, calls.
	if count > 9 || count >= coldCount {
		t.Fatalf("warm Collect ran %d commands (cold %d)", count, coldCount)
	}
	c.invalidate()
	count = 0
	c.Collect(context.Background(), false, 10808)
	if count <= 9 {
		t.Fatal("invalidate did not refresh slow facts")
	}
}

func TestSIMChangeRereadsIdentity(t *testing.T) {
	sim := "/SIM/1"
	run := reviewRunner(func(_ context.Context, n string, a ...string) (string, error) {
		line := strings.Join(a, " ")
		switch {
		case line == "-m any -K":
			return "modem.generic.state : registered\nmodem.generic.sim : " + sim, nil
		case strings.HasPrefix(line, "-i "):
			return "sim.properties.iccid : " + strings.TrimPrefix(a[1], "/SIM/"), nil
		}
		return "", nil
	})
	c := NewCollector(run)
	if c.Collect(context.Background(), false, 0).ICCID != "1" {
		t.Fatal("first SIM")
	}
	sim = "/SIM/2"
	if got := c.Collect(context.Background(), false, 0).ICCID; got != "2" {
		t.Fatal("stale ICCID after SIM change:", got)
	}
}

func TestSampleDelayFollowsViewers(t *testing.T) {
	idle, recent := 5*time.Minute, 5*time.Second
	cases := []struct {
		snap       StatusSnapshot
		standalone string
		since      time.Duration
		want       time.Duration
	}{
		{StatusSnapshot{}, "", recent, 2500 * time.Millisecond},
		{StatusSnapshot{}, "", idle, 15 * time.Second},
		{StatusSnapshot{PowerSource: "power_bank"}, "", recent, 5 * time.Second},
		{StatusSnapshot{}, "inbox", recent, 20 * time.Second},
		{StatusSnapshot{ActiveCalls: []LiveCallItem{{ID: "1"}}}, "inbox", idle, time.Second},
	}
	for i, c := range cases {
		if got := sampleDelay(c.snap, c.standalone, c.since); got != c.want || got >= 40*time.Second {
			t.Errorf("case %d: %v want %v", i, got, c.want)
		}
	}
}

func TestTimelineBatchesFlashWrites(t *testing.T) {
	path := t.TempDir() + "/events.json"
	tl := &Timeline{path: path}
	tl.add("a")
	tl.add("b")
	tl.add("c")
	var saved []Event
	if err := readJSON(path, &saved); err != nil || len(saved) != 1 {
		t.Fatal("expected only the first event on flash before the interval", saved, err)
	}
	tl.flush()
	if err := readJSON(path, &saved); err != nil || len(saved) != 3 {
		t.Fatal("flush lost events", saved, err)
	}
}
