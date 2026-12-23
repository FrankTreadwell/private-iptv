package vpn

// Manager owns the tunnel lifecycle: connect, health monitoring, automatic
// reconnect, and the kill switch. While the state is anything but
// "connected", the gateway refuses every request and all in-flight streams
// are cut.

import (
	"context"
	"errors"
	"fmt"
	"sync"
	"sync/atomic"
	"time"
)

const (
	StateDisconnected = "disconnected"
	StateConnecting   = "connecting"
	StateConnected    = "connected"
	StateReconnecting = "reconnecting"
	StateFailed       = "failed"
)

type Config struct {
	Username string `json:"username"`
	Password string `json:"password"`
	Region   string `json:"region"` // region id, or "auto"
}

type Status struct {
	State           string   `json:"state"`
	Healthy         bool     `json:"healthy"`
	Error           string   `json:"error,omitempty"`
	Region          string   `json:"region,omitempty"`
	RegionName      string   `json:"regionName,omitempty"`
	Server          string   `json:"server,omitempty"`
	PeerIP          string   `json:"peerIp,omitempty"`
	DNS             []string `json:"dns,omitempty"`
	GatewayPort     int      `json:"gatewayPort,omitempty"`
	GatewayToken    string   `json:"gatewayToken,omitempty"`
	ConnectedAt     int64    `json:"connectedAt,omitempty"`
	HandshakeAgeSec int64    `json:"handshakeAgeSec,omitempty"`
	RxBytes         int64    `json:"rxBytes"`
	TxBytes         int64    `json:"txBytes"`
}

type Manager struct {
	mu sync.Mutex // serializes connect / disconnect / reconnect

	tun     atomic.Pointer[tunnel]
	state   atomic.Value // string
	lastErr atomic.Value // string
	gw      atomic.Pointer[Gateway]

	sessMu     sync.Mutex
	sessCancel context.CancelFunc

	cfg     Config
	token   string
	tokenAt time.Time
	regions []Region
	lastCN  string // server used last; a new tunnel tries the others first
}

func NewManager() *Manager {
	m := &Manager{}
	m.state.Store(StateDisconnected)
	m.lastErr.Store("")
	return m
}

func (m *Manager) setState(s string) { m.state.Store(s) }
func (m *Manager) setErr(err error) {
	if err == nil {
		m.lastErr.Store("")
	} else {
		m.lastErr.Store(err.Error())
	}
}

// activeTunnel returns the tunnel only when it is verified and healthy.
func (m *Manager) activeTunnel() *tunnel {
	if m.state.Load().(string) != StateConnected {
		return nil
	}
	return m.tun.Load()
}

func (m *Manager) newSession() context.Context {
	m.sessMu.Lock()
	defer m.sessMu.Unlock()
	if m.sessCancel != nil {
		m.sessCancel()
	}
	ctx, cancel := context.WithCancel(context.Background())
	m.sessCancel = cancel
	return ctx
}

func (m *Manager) cancelSession() {
	m.sessMu.Lock()
	defer m.sessMu.Unlock()
	if m.sessCancel != nil {
		m.sessCancel()
		m.sessCancel = nil
	}
}

// dropLocked tears the tunnel down; every stream using it dies immediately.
func (m *Manager) dropLocked() {
	if t := m.tun.Swap(nil); t != nil {
		t.close()
	}
}

func (m *Manager) Connect(cfg Config) Status {
	m.cancelSession() // interrupt a reconnect loop so we can take the lock
	m.mu.Lock()
	defer m.mu.Unlock()

	m.setState(StateConnecting)
	m.dropLocked()
	m.setErr(nil)
	if cfg.Username == "" || cfg.Password == "" {
		m.setState(StateFailed)
		m.setErr(errors.New("PIA username and password are required"))
		return m.Status()
	}
	if cfg != m.cfg {
		m.token = ""
		m.regions = nil
	}
	m.cfg = cfg

	if m.gw.Load() == nil {
		gw, err := newGateway(m)
		if err != nil {
			m.setState(StateFailed)
			m.setErr(err)
			return m.Status()
		}
		m.gw.Store(gw)
	}

	sess := m.newSession()
	ctx, cancel := context.WithTimeout(sess, 60*time.Second)
	defer cancel()
	if err := m.establishLocked(ctx); err != nil {
		m.setState(StateFailed)
		m.setErr(err)
		return m.Status()
	}
	go m.monitor(sess)
	return m.Status()
}

func (m *Manager) Disconnect() {
	m.cancelSession()
	m.mu.Lock()
	defer m.mu.Unlock()
	m.setState(StateDisconnected)
	m.dropLocked()
	m.setErr(nil)
	m.token = ""
	m.regions = nil
}

// rotateServers moves the server used last to the end, so a fresh tunnel comes
// out of a different address when the region has more than one server (an IPTV
// provider may be refusing the old one).
func rotateServers(servers []WGServer, lastCN string) []WGServer {
	out := make([]WGServer, 0, len(servers))
	var last []WGServer
	for _, s := range servers {
		if lastCN != "" && s.CN == lastCN {
			last = append(last, s)
		} else {
			out = append(out, s)
		}
	}
	return append(out, last...)
}

func (m *Manager) establishLocked(ctx context.Context) error {
	if m.token == "" || time.Since(m.tokenAt) > 20*time.Hour {
		tok, err := GetToken(ctx, m.cfg.Username, m.cfg.Password)
		if err != nil {
			return err
		}
		m.token, m.tokenAt = tok, time.Now()
	}
	if m.regions == nil {
		rs, err := FetchRegions(ctx)
		if err != nil {
			return err
		}
		m.regions = rs
	}
	region, err := pickRegion(ctx, m.regions, m.cfg.Region)
	if err != nil {
		m.regions = nil // refresh next time
		return err
	}

	var lastErr error
	for _, srv := range rotateServers(region.Servers.WG, m.lastCN) {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		priv, pub, err := genKeyPair()
		if err != nil {
			return err
		}
		ak, err := addKey(ctx, srv, m.token, pub)
		if errors.Is(err, errTokenRejected) {
			m.token = ""
			return errors.New("PIA session token rejected; will log in again")
		}
		if err != nil {
			lastErr = err
			continue
		}
		t, err := startTunnel(ctx, ak, priv, region, srv)
		if err != nil {
			lastErr = err
			continue
		}
		m.tun.Store(t)
		m.lastCN = srv.CN
		m.setErr(nil)
		m.setState(StateConnected)
		return nil
	}
	m.regions = nil
	if lastErr == nil {
		lastErr = fmt.Errorf("no WireGuard servers in region %s", region.Name)
	}
	return lastErr
}

// monitor watches tunnel health. Detection: WireGuard handshake older than
// 180s, or two consecutive failed in-tunnel DNS probes after 20s with no
// received bytes. On failure the tunnel is dropped first (kill switch), then
// reconnect is attempted with backoff until it works or the session ends.
func (m *Manager) monitor(sess context.Context) {
	tick := time.NewTicker(2 * time.Second)
	defer tick.Stop()
	var lastRx int64
	lastRxChange := time.Now()
	probeFails := 0
	lastProbe := time.Time{}

	for {
		select {
		case <-sess.Done():
			return
		case <-tick.C:
		}
		t := m.tun.Load()
		if t == nil || m.state.Load().(string) != StateConnected {
			continue
		}
		st := t.stats()
		healthy := !st.lastHandshake.IsZero() && time.Since(st.lastHandshake) < maxHandshakeAge
		if st.rx != lastRx {
			lastRx, lastRxChange, probeFails = st.rx, time.Now(), 0
		} else if healthy && time.Since(lastRxChange) > 20*time.Second && time.Since(lastProbe) > 8*time.Second {
			lastProbe = time.Now()
			if err := t.probe(sess); err != nil {
				probeFails++
			} else {
				probeFails = 0
				lastRxChange = time.Now()
			}
			if probeFails >= 2 {
				healthy = false
			}
		}
		if healthy {
			continue
		}
		if !m.reconnect(sess) {
			return
		}
		lastRx, lastRxChange, probeFails = 0, time.Now(), 0
	}
}

func (m *Manager) reconnect(sess context.Context) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	if sess.Err() != nil {
		return false
	}
	m.setState(StateReconnecting) // gateway refuses from this instant
	m.dropLocked()
	m.setErr(errors.New("VPN tunnel lost; reconnecting"))
	backoff := 2 * time.Second
	for {
		ctx, cancel := context.WithTimeout(sess, 45*time.Second)
		err := m.establishLocked(ctx)
		cancel()
		if err == nil {
			return true
		}
		if sess.Err() != nil {
			return false
		}
		m.setErr(fmt.Errorf("reconnecting: %w", err))
		m.mu.Unlock()
		select {
		case <-sess.Done():
			m.mu.Lock()
			return false
		case <-time.After(backoff):
		}
		m.mu.Lock()
		if sess.Err() != nil {
			return false
		}
		if backoff < 30*time.Second {
			backoff *= 2
		}
	}
}

func (m *Manager) Status() Status {
	s := Status{State: m.state.Load().(string), Error: m.lastErr.Load().(string)}
	if gw := m.gw.Load(); gw != nil {
		s.GatewayPort, s.GatewayToken = gw.Port, gw.Token
	}
	if t := m.tun.Load(); t != nil {
		st := t.stats()
		s.Region, s.RegionName, s.Server = t.region.ID, t.region.Name, t.server.CN
		s.PeerIP, s.DNS, s.ConnectedAt = t.peerIP, t.dns, t.startedAt.Unix()
		s.RxBytes, s.TxBytes = st.rx, st.tx
		if !st.lastHandshake.IsZero() {
			s.HandshakeAgeSec = int64(time.Since(st.lastHandshake).Seconds())
		}
	}
	s.Healthy = s.State == StateConnected && m.tun.Load() != nil
	return s
}
