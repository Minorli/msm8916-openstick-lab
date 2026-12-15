package agent

import (
	"context"
	"strings"
)

// maxModemSMS bounds one listing. Modem and SIM storage hold far fewer.
const maxModemSMS = 255

// collectSMS lists every message on the modem. Messages in a final state are
// cached per modem session, so an unchanged inbox costs one command per tick.
func (c *Collector) collectSMS(ctx context.Context, owner string) []LiveSMSItem {
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-list-sms", "-J")
	if err != nil {
		out, err = c.Runner.Run(ctx, "mmcli", "-m", "any", "--messaging-list-sms")
		if err != nil {
			return []LiveSMSItem{}
		}
	}
	c.smsMu.Lock()
	if owner == "" || owner != c.smsOwner {
		c.smsCache = map[string]LiveSMSItem{}
		c.smsOwner = owner
	}
	cache := c.smsCache
	c.smsMu.Unlock()

	matches := smsIDRegex.FindAllStringSubmatch(out, maxModemSMS)
	seen := map[string]bool{}
	items := make([]LiveSMSItem, 0, len(matches))
	for _, m := range matches {
		id := m[1]
		if seen[id] {
			continue
		}
		seen[id] = true
		if item, ok := cache[id]; ok && owner != "" {
			items = append(items, item)
			continue
		}
		item, ok := c.readSMS(ctx, id)
		if !ok {
			continue
		}
		items = append(items, item)
		if owner != "" && (item.State == "received" || item.State == "sent") {
			c.smsMu.Lock()
			if c.smsOwner == owner {
				c.smsCache[id] = item
			}
			c.smsMu.Unlock()
		}
	}
	c.smsMu.Lock()
	if c.smsOwner == owner {
		for id := range c.smsCache {
			if !seen[id] {
				delete(c.smsCache, id)
			}
		}
	}
	c.smsMu.Unlock()
	return items
}

func (c *Collector) readSMS(ctx context.Context, id string) (LiveSMSItem, bool) {
	if rawJSON, err := c.Runner.Run(ctx, "mmcli", "--sms="+id, "-J"); err == nil {
		if item, ok := ParseMMCLISMSJSON(id, rawJSON); ok {
			return item, true
		}
	}
	detail, err := c.Runner.Run(ctx, "mmcli", "--sms="+id, "-K")
	if err != nil {
		return LiveSMSItem{}, false
	}
	item := LiveSMSItem{ID: id, Number: "未知", State: "received"}
	for _, line := range nonEmptyLines(detail) {
		idx := strings.IndexByte(line, ':')
		if idx < 0 {
			continue
		}
		k := strings.TrimSpace(line[:idx])
		v := strings.TrimSpace(line[idx+1:])
		switch k {
		case "sms.content.number":
			item.Number = v
		case "sms.content.text":
			item.Text = v
		case "sms.properties.timestamp":
			item.Timestamp = v
		case "sms.properties.state":
			item.State = v
		}
	}
	return item, item.Text != ""
}

func (c *Collector) collectCalls(ctx context.Context) []LiveCallItem {
	out, err := c.Runner.Run(ctx, "mmcli", "-m", "any", "--voice-list-calls", "-J")
	if err != nil {
		return []LiveCallItem{}
	}
	matches := callIDRegex.FindAllStringSubmatch(out, 20)
	seen := map[string]bool{}
	items := make([]LiveCallItem, 0, len(matches))
	for _, m := range matches {
		id := m[1]
		if seen[id] {
			continue
		}
		seen[id] = true
		if rawJSON, err := c.Runner.Run(ctx, "mmcli", "-o", id, "-J"); err == nil {
			if item, ok := ParseMMCLICallJSON(id, rawJSON); ok {
				items = append(items, item)
			}
		}
	}
	return items
}
