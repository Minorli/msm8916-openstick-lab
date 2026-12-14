package socks5

import (
	"encoding/binary"
	"io"
	"net"
	"testing"
)

func TestSOCKS5ConnectRoundTrip(t *testing.T) {
	clientSide, serverSide := net.Pipe()
	defer clientSide.Close()

	var dialedTarget string
	go handleConn(serverSide, func(target string) (net.Conn, error) {
		dialedTarget = target
		a, b := net.Pipe()
		go func() {
			defer b.Close()
			_, _ = io.Copy(b, b)
		}()
		return a, nil
	})

	// Greeting: VER=5, NMETHODS=1, NO AUTH
	if _, err := clientSide.Write([]byte{0x05, 0x01, 0x00}); err != nil {
		t.Fatal(err)
	}
	greetResp := make([]byte, 2)
	if _, err := io.ReadFull(clientSide, greetResp); err != nil {
		t.Fatal(err)
	}
	if greetResp[0] != 0x05 || greetResp[1] != 0x00 {
		t.Fatalf("bad greeting reply: %v", greetResp)
	}

	// CONNECT 192.168.10.2:443
	req := []byte{0x05, 0x01, 0x00, 0x01, 192, 168, 10, 2, 0, 0}
	binary.BigEndian.PutUint16(req[8:], 443)
	if _, err := clientSide.Write(req); err != nil {
		t.Fatal(err)
	}
	reply := make([]byte, 10)
	if _, err := io.ReadFull(clientSide, reply); err != nil {
		t.Fatal(err)
	}
	if reply[1] != 0x00 {
		t.Fatalf("connect failed: code=%d", reply[1])
	}
	if dialedTarget != "192.168.10.2:443" {
		t.Fatalf("dialedTarget=%q want 192.168.10.2:443", dialedTarget)
	}

	payload := []byte("hello-mysticks-socks5")
	if _, err := clientSide.Write(payload); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len(payload))
	if _, err := io.ReadFull(clientSide, got); err != nil {
		t.Fatal(err)
	}
	if string(got) != string(payload) {
		t.Fatalf("echo=%q want %q", string(got), string(payload))
	}
}
