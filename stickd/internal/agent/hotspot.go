package agent

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Only an active, private, shared AP address may become a management origin.
func hotspotIP(st StatusSnapshot) net.IP {
	ip := net.ParseIP(st.WiFiIP).To4()
	if st.WiFiRole != "ap" || !ip.IsPrivate() {
		return nil
	}
	return ip
}

func validHotspotPair(pair *tls.Certificate, ip net.IP, now time.Time) bool {
	return pair != nil && pair.Leaf != nil && !now.Before(pair.Leaf.NotBefore) &&
		pair.Leaf.NotAfter.After(now.Add(24*time.Hour)) && pair.Leaf.VerifyHostname(ip.String()) == nil
}

// Called only from the single snapshot writer. Do not generate keys or write
// to flash in response to unauthenticated TLS handshakes.
func hotspotPair(dir string, ip net.IP, cached *tls.Certificate) (*tls.Certificate, error) {
	if ip == nil {
		return nil, nil
	}
	now := time.Now()
	if validHotspotPair(cached, ip, now) {
		return cached, nil
	}
	cert, key := filepath.Join(dir, "hotspot.crt"), filepath.Join(dir, "hotspot.key")
	pair, err := tls.LoadX509KeyPair(cert, key)
	if err == nil {
		pair.Leaf, err = x509.ParseCertificate(pair.Certificate[0])
		if err == nil && validHotspotPair(&pair, ip, now) {
			return &pair, nil
		}
	}
	// Reissue just the certificate on a subnet change, preserving the device key.
	var k *ecdsa.PrivateKey
	raw, err := os.ReadFile(key)
	if os.IsNotExist(err) {
		k, err = ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if err != nil {
			return nil, err
		}
		priv, err := x509.MarshalECPrivateKey(k)
		if err != nil {
			return nil, err
		}
		if err = writeAtomic(key, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: priv}), 0600); err != nil {
			return nil, err
		}
	} else if err != nil {
		return nil, err
	} else {
		block, _ := pem.Decode(raw)
		if block == nil {
			return nil, errors.New("热点私钥损坏")
		}
		k, err = x509.ParseECPrivateKey(block.Bytes)
		if err != nil {
			return nil, err
		}
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 125))
	if err != nil {
		return nil, err
	}
	tmpl := &x509.Certificate{SerialNumber: serial, NotBefore: now.Add(-24 * time.Hour), NotAfter: now.AddDate(5, 0, 0), IPAddresses: []net.IP{ip}, KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &k.PublicKey, k)
	if err != nil {
		return nil, err
	}
	if err = writeAtomic(cert, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), 0600); err != nil {
		return nil, err
	}
	leaf, err := x509.ParseCertificate(der)
	if err != nil {
		return nil, err
	}
	return &tls.Certificate{Certificate: [][]byte{der}, PrivateKey: k, Leaf: leaf}, nil
}

func (f *snapshotFeed) getCertificate(*tls.ClientHelloInfo) (*tls.Certificate, error) {
	f.mu.RLock()
	defer f.mu.RUnlock()
	if f.hotspotCert == nil {
		return nil, errors.New("热点 HTTPS 未就绪")
	}
	return f.hotspotCert, nil
}

func fingerprint(cert *tls.Certificate) string {
	if cert == nil {
		return ""
	}
	return fmt.Sprintf("%x", sha256.Sum256(cert.Certificate[0]))
}

func validateGateway(cidr string, conflicts ...string) error {
	ip, n, err := net.ParseCIDR(cidr)
	if err != nil || ip.To4() == nil || !ip.IsPrivate() || ip.String()+"/24" != cidr || ip.To4()[3] != 1 {
		return errors.New("网关需为独立私网的 .1/24 地址")
	}
	for _, other := range conflicts {
		if other == "" {
			continue
		}
		_, subnet, err := net.ParseCIDR(other)
		if err != nil {
			return errors.New("无法确认已有网段")
		}
		if subnet.Contains(ip) || n.Contains(subnet.IP) {
			return errors.New("与 USB、热点或家庭网段冲突")
		}
	}
	return nil
}

func (c *Controller) checkGateway(ctx context.Context, cidr, other string) error {
	raw, err := os.ReadFile(Option121ConfPath)
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	nets, _ := ParseOption121Config(string(raw))
	addr, err := c.Runner.Run(ctx, "nmcli", "-g", "ipv4.addresses", "con", "show", other)
	if err != nil {
		return fmt.Errorf("无法读取 %s 地址", other)
	}
	if strings.TrimSpace(addr) == "" {
		if other == "WIFI" {
			addr = "10.42.0.1/24"
		} else {
			addr = c.DetectUSBGatewayIP(ctx) + "/24"
		}
	}
	nets = append(nets, strings.FieldsFunc(addr, func(r rune) bool { return r == ',' || r == '\n' || r == ' ' })...)
	if other == "WIFI" {
		live, err := c.Runner.Run(ctx, "nmcli", "-g", "IP4.ADDRESS", "dev", "show", "wlan0")
		if err != nil {
			return errors.New("无法确认无线网段")
		}
		nets = append(nets, strings.Fields(live)...)
	}
	return validateGateway(cidr, nets...)
}
