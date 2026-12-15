//go:build !linux

package agent

import (
	"context"
	"net"
)

func underlayDNS(ctx context.Context, network, address string) (net.Conn, error) {
	return (&net.Dialer{}).DialContext(ctx, network, address)
}
