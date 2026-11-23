package vpn

// A userspace WireGuard tunnel (wireguard-go + gVisor netstack). The tunnel
// owns its own TCP/IP stack: anything dialed through tunnel.dial physically
// cannot leave the machine except as encrypted WireGuard packets to PIA.

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"time"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

const (
	tunnelMTU = 1420
	// WireGuard discards keys REJECT_AFTER_TIME (180s) after a handshake; a
	// tunnel without a fresh handshake by then cannot carry traffic.
	maxHandshakeAge = 180 * time.Second
	probeHost       = "www.privateinternetaccess.com"
)

type tunnel struct {
	dev    *device.Device
	tnet   *netstack.Net
	client *http.Client
	ctx    context.Context // canceled when the tunnel is torn down
	cancel context.CancelFunc

	region    Region
	server    WGServer
	peerIP    string
	dns       []string
	startedAt time.Time
}

func parseAddr(s string) (netip.Addr, error) {
	s = strings.TrimSpace(s)
	if i := strings.IndexByte(s, '/'); i >= 0 {
		s = s[:i]
	}
	return netip.ParseAddr(s)
}

func startTunnel(ctx context.Context, ak *addKeyResp, priv [32]byte, region Region, srv WGServer) (*tunnel, error) {
	peer, err := parseAddr(ak.PeerIP)
	if err != nil {
		return nil, fmt.Errorf("bad peer IP from PIA: %w", err)
	}
	var dns []netip.Addr
	var dnsStr []string
	for _, d := range ak.DNSServers {
		if a, err := parseAddr(d); err == nil && a.Is4() {
			dns = append(dns, a)
			dnsStr = append(dnsStr, a.String())
		}
	}
	if len(dns) == 0 {
		return nil, errors.New("PIA returned no usable DNS servers")
	}
	serverKey, err := base64.StdEncoding.DecodeString(ak.ServerKey)
	if err != nil || len(serverKey) != 32 {
		return nil, errors.New("bad server key from PIA")
	}

	tdev, tnet, err := netstack.CreateNetTUN([]netip.Addr{peer}, dns, tunnelMTU)
	if err != nil {
		return nil, fmt.Errorf("create netstack: %w", err)
	}
	dev := device.NewDevice(tdev, conn.NewDefaultBind(), device.NewLogger(device.LogLevelError, "wg: "))
	cfg := fmt.Sprintf("private_key=%s\npublic_key=%s\nendpoint=%s\nallowed_ip=0.0.0.0/0\npersistent_keepalive_interval=25\n",
		hex.EncodeToString(priv[:]), hex.EncodeToString(serverKey),
		net.JoinHostPort(ak.ServerIP, strconv.Itoa(ak.ServerPort)))
	if err := dev.IpcSet(cfg); err != nil {
		dev.Close()
		return nil, fmt.Errorf("configure WireGuard: %w", err)
	}
	if err := dev.Up(); err != nil {
		dev.Close()
		return nil, fmt.Errorf("bring WireGuard up: %w", err)
	}

	tctx, cancel := context.WithCancel(context.Background())
	t := &tunnel{
		dev: dev, tnet: tnet, ctx: tctx, cancel: cancel,
		region: region, server: srv, peerIP: peer.String(), dns: dnsStr,
		startedAt: time.Now(),
	}
	t.client = &http.Client{
		Transport: &http.Transport{
			Proxy:                 nil, // never consult system proxies
			DialContext:           func(ctx context.Context, _, addr string) (net.Conn, error) { return t.dial(ctx, addr) },
			ForceAttemptHTTP2:     true,
			MaxIdleConns:          64,
			MaxIdleConnsPerHost:   16,
			IdleConnTimeout:       90 * time.Second,
			TLSHandshakeTimeout:   12 * time.Second,
			ResponseHeaderTimeout: 25 * time.Second,
			ExpectContinueTimeout: time.Second,
			ReadBufferSize:        64 << 10,
			WriteBufferSize:       16 << 10,
		},
	}

	// Prove the data path: resolve a name via PIA's in-tunnel DNS server
	// (only reachable through the tunnel), then require a completed handshake.
	vctx, vcancel := context.WithTimeout(ctx, 15*time.Second)
	defer vcancel()
	if _, err := tnet.LookupContextHost(vctx, probeHost); err != nil {
		t.close()
		return nil, fmt.Errorf("tunnel verification failed (DNS through tunnel): %w", err)
	}
	if t.lastHandshake().IsZero() {
		t.close()
		return nil, errors.New("tunnel verification failed: no WireGuard handshake")
	}
	return t, nil
}

// dial opens a TCP connection through the tunnel. IPv4 only: the tunnel has
// no IPv6 route, so v6 can neither work nor leak.
func (t *tunnel) dial(ctx context.Context, addr string) (net.Conn, error) {
	if t.ctx.Err() != nil {
		return nil, errors.New("tunnel closed")
	}
	return t.tnet.DialContext(ctx, "tcp4", addr)
}

func (t *tunnel) close() {
	t.cancel()
	if tr, ok := t.client.Transport.(*http.Transport); ok {
		tr.CloseIdleConnections()
	}
	t.dev.Close()
}

type wgStats struct {
	lastHandshake time.Time
	rx, tx        int64
}

func (t *tunnel) stats() wgStats {
	var s wgStats
	out, err := t.dev.IpcGet()
	if err != nil {
		return s
	}
	var hsSec, hsNsec int64
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		k, v, ok := strings.Cut(sc.Text(), "=")
		if !ok {
			continue
		}
		switch k {
		case "last_handshake_time_sec":
			hsSec, _ = strconv.ParseInt(v, 10, 64)
		case "last_handshake_time_nsec":
			hsNsec, _ = strconv.ParseInt(v, 10, 64)
		case "rx_bytes":
			s.rx, _ = strconv.ParseInt(v, 10, 64)
		case "tx_bytes":
			s.tx, _ = strconv.ParseInt(v, 10, 64)
		}
	}
	if hsSec > 0 {
		s.lastHandshake = time.Unix(hsSec, hsNsec)
	}
	return s
}

func (t *tunnel) lastHandshake() time.Time { return t.stats().lastHandshake }

func (t *tunnel) probe(ctx context.Context) error {
	ctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	_, err := t.tnet.LookupContextHost(ctx, probeHost)
	return err
}
