package agent

import (
	"context"
	"net"
	"syscall"
)

func underlayDNS(ctx context.Context, network, address string) (net.Conn, error) {
	// Use the tunnel's own routing mark so endpoint lookups cannot depend on home.
	d := net.Dialer{Control: func(_, _ string, raw syscall.RawConn) error {
		var e error
		if err := raw.Control(func(fd uintptr) {
			e = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_MARK, wgRoutingMark)
		}); err != nil {
			return err
		}
		return e
	}}
	return d.DialContext(ctx, network, address)
}
