// Package syncsvc lets the PC app serve its settings to the Android app on
// the local network, so the phone needs no configuration.
//
// Security model (the payload contains PIA and IPTV credentials):
//   - Each side has a static X25519 key. Responses are sealed with
//     XChaCha20-Poly1305 under HKDF(ECDH(server, client), client nonce), so
//     only the requesting device can read them, and only the real PC (whose
//     key the device pinned on first contact) can produce them.
//   - The PC serves a device only after the user approves it once in the PC
//     app. Both screens show a 6-digit code derived from both keys, so a
//     rogue device can't pass itself off as the user's phone.
//   - Discovery is a UDP broadcast on the LAN; it reveals only the PC's
//     public key and HTTP port.
package syncsvc

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"sort"
	"strconv"
	"sync"
	"time"

	"golang.org/x/crypto/chacha20poly1305"
	"golang.org/x/crypto/curve25519"
	"golang.org/x/crypto/hkdf"
)

const (
	DefaultHTTPPort = 47800
	DiscoveryPort   = 47801
	discoverMsg     = "PIPTV-DISCOVER-1"
	serverMsgType   = "PIPTV-SERVER-1"
	hkdfInfo        = "private-iptv sync v1"
	longPollWait    = 25 * time.Second
	maxPending      = 16
	// A pull can carry the device's own settings (favorites, pinned guides…),
	// sealed: allow plenty of room (this was 4 KB and silently rejected them).
	maxPullBody = 8 << 20
)

var b64 = base64.StdEncoding

// PairCode is the 6-digit code shown on both devices during approval.
func PairCode(clientPub, serverPub []byte) string {
	h := sha256.Sum256(append(append([]byte("piptv-pair"), clientPub...), serverPub...))
	return fmt.Sprintf("%06d", binary.BigEndian.Uint32(h[:4])%1_000_000)
}

func pubFromPriv(priv []byte) ([]byte, error) { return curve25519.X25519(priv, curve25519.Basepoint) }

func sessionAEAD(priv, peerPub, salt []byte) (cipherAEAD, error) {
	shared, err := curve25519.X25519(priv, peerPub)
	if err != nil {
		return nil, err
	}
	key := make([]byte, chacha20poly1305.KeySize)
	if _, err := io.ReadFull(hkdf.New(sha256.New, shared, salt, []byte(hkdfInfo)), key); err != nil {
		return nil, err
	}
	return chacha20poly1305.NewX(key)
}

type cipherAEAD interface {
	Seal(dst, nonce, plaintext, additionalData []byte) []byte
	Open(dst, nonce, ciphertext, additionalData []byte) ([]byte, error)
	NonceSize() int
}

// ---------------------------------------------------------------- server

// Device is a phone/tablet that asked to sync.
type Device struct {
	Pub      string `json:"pub"`
	Name     string `json:"name"`
	Status   string `json:"status"` // approved | denied | pending
	Code     string `json:"code"`
	LastSeen int64  `json:"lastSeen"`
}

// ServerState is what the PC app persists (in its encrypted settings).
type ServerState struct {
	Priv    string   `json:"priv"`
	Devices []Device `json:"devices"`
}

type Server struct {
	mu       sync.Mutex
	priv     []byte
	pub      []byte
	devices  map[string]*Device // by pub (b64)
	payload  []byte
	version  int64                // bumps on any change (settings or guide); long-polls compare it
	snaps    map[string]*snapshot // by device pub; memory only
	epg      shared               // the finished guide
	genres   *genreStore          // from TMDB; nil = none yet
	watched  watchedDoc           // see watched.go
	changed  chan struct{}
	httpSrv  *http.Server
	udp      *net.UDPConn
	port     int
	name     string
	stateGen int64 // bumps when persisted state changes
}

type pullReq struct {
	Name  string `json:"name"`
	Pub   string `json:"pub"`
	Nonce string `json:"nonce"`
	Known int64  `json:"known"`
	Wait  bool   `json:"wait"`
	// Up: the device's own settings, sealed for the PC (nonce||ciphertext,
	// b64). Lets the PC restore a setup that only survives on the device.
	Up string `json:"up,omitempty"`
}

type pullResp struct {
	Status    string `json:"status"` // ok | pending | denied
	Code      string `json:"code,omitempty"`
	Version   int64  `json:"version,omitempty"`
	EpgVer    int64  `json:"epgVersion,omitempty"` // fetch /v1/epg when this changes
	GenresVer int64  `json:"genresVersion,omitempty"`
	WatchVer  int64  `json:"watchedVersion,omitempty"`
	ServerPub string `json:"serverPub"`
	Nonce     string `json:"nonce,omitempty"`
	Box       string `json:"box,omitempty"`
}

func NewServer(state ServerState) (*Server, error) {
	s := &Server{devices: map[string]*Device{}, changed: make(chan struct{}), payload: []byte("{}"), snaps: map[string]*snapshot{}}
	if p, err := b64.DecodeString(state.Priv); err == nil && len(p) == 32 {
		s.priv = p
	} else {
		s.priv = make([]byte, 32)
		if _, err := rand.Read(s.priv); err != nil {
			return nil, err
		}
		s.stateGen++
	}
	pub, err := pubFromPriv(s.priv)
	if err != nil {
		return nil, err
	}
	s.pub = pub
	for _, d := range state.Devices {
		if d.Status == "approved" || d.Status == "denied" {
			dd := d
			s.devices[d.Pub] = &dd
		}
	}
	s.name, _ = os.Hostname()
	return s, nil
}

// Start listens on the LAN (HTTP + UDP discovery).
func (s *Server) Start(port int) error {
	ln, err := net.Listen("tcp4", ":"+strconv.Itoa(port))
	if err != nil {
		ln, err = net.Listen("tcp4", ":0") // port taken: any port, discovery tells clients
		if err != nil {
			return err
		}
	}
	s.port = ln.Addr().(*net.TCPAddr).Port
	mux := http.NewServeMux()
	mux.HandleFunc("/v1/pull", s.handlePull)
	mux.HandleFunc("/v1/epg", s.handleEPG)
	mux.HandleFunc("/v1/genres", s.handleGenres)
	mux.HandleFunc("/v1/watched", s.handleWatched)
	s.httpSrv = &http.Server{Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	go s.httpSrv.Serve(ln)
	if u, err := net.ListenUDP("udp4", &net.UDPAddr{Port: DiscoveryPort}); err == nil {
		s.udp = u
		go s.discoveryLoop()
	}
	return nil
}

func (s *Server) Stop() {
	if s.httpSrv != nil {
		s.httpSrv.Close()
	}
	if s.udp != nil {
		s.udp.Close()
	}
}

func (s *Server) discoveryLoop() {
	buf := make([]byte, 512)
	for {
		n, from, err := s.udp.ReadFromUDP(buf)
		if err != nil {
			return
		}
		if string(bytes.TrimSpace(buf[:n])) != discoverMsg {
			continue
		}
		reply, _ := json.Marshal(map[string]any{"t": serverMsgType, "port": s.port, "name": s.name, "pub": b64.EncodeToString(s.pub)})
		s.udp.WriteToUDP(reply, from)
	}
}

// Publish replaces the settings payload served to devices.
func (s *Server) Publish(payload []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if bytes.Equal(payload, s.payload) {
		return
	}
	s.payload = append([]byte(nil), payload...)
	s.version++
	close(s.changed) // wake long-polls
	s.changed = make(chan struct{})
}

// Decide approves or denies a device (by public key).
func (s *Server) Decide(pub string, approve bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	d := s.devices[pub]
	if d == nil {
		return
	}
	if approve {
		d.Status = "approved"
	} else {
		d.Status = "denied"
	}
	s.stateGen++
}

// Forget removes a device entirely (it will have to be approved again).
func (s *Server) Forget(pub string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.devices, pub)
	delete(s.snaps, pub)
	s.stateGen++
}

func (s *Server) handlePull(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost {
		http.Error(w, "method", http.StatusMethodNotAllowed)
		return
	}
	var req pullReq
	if err := json.NewDecoder(io.LimitReader(r.Body, maxPullBody)).Decode(&req); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	cpub, err1 := b64.DecodeString(req.Pub)
	salt, err2 := b64.DecodeString(req.Nonce)
	if err1 != nil || err2 != nil || len(cpub) != 32 || len(salt) < 16 || len(salt) > 64 {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	name := req.Name
	if len(name) > 64 {
		name = name[:64]
	}
	code := PairCode(cpub, s.pub)

	s.mu.Lock()
	d := s.devices[req.Pub]
	if d == nil {
		if s.pendingCountLocked() >= maxPending {
			s.mu.Unlock()
			http.Error(w, "busy", http.StatusTooManyRequests)
			return
		}
		d = &Device{Pub: req.Pub, Name: name, Status: "pending", Code: code}
		s.devices[req.Pub] = d
	}
	d.LastSeen = time.Now().Unix()
	if d.Status == "pending" && name != "" {
		d.Name = name
	}
	status := d.Status
	s.mu.Unlock()
	if status == "approved" && req.Up != "" {
		s.storeSnapshot(req.Pub, cpub, salt, req.Up)
	}

	if status != "approved" {
		writeJSON(w, http.StatusForbidden, pullResp{Status: status, Code: code, ServerPub: b64.EncodeToString(s.pub)})
		return
	}

	if req.Wait {
		s.mu.Lock()
		ch, ver := s.changed, s.version
		s.mu.Unlock()
		if req.Known == ver {
			t := time.NewTimer(longPollWait)
			select {
			case <-ch:
			case <-t.C:
			case <-r.Context().Done():
				t.Stop()
				return
			}
			t.Stop()
		}
	}

	s.mu.Lock()
	payload, ver, epgVer, watchVer, genresVer := s.payload, s.version, s.epg.ver, s.watched.ver, int64(0)
	if s.genres != nil {
		genresVer = s.genres.ver
	}
	still := s.devices[req.Pub] != nil && s.devices[req.Pub].Status == "approved" // revoked while waiting?
	s.mu.Unlock()
	if !still {
		writeJSON(w, http.StatusForbidden, pullResp{Status: "denied", ServerPub: b64.EncodeToString(s.pub)})
		return
	}
	aead, err := sessionAEAD(s.priv, cpub, salt)
	if err != nil {
		http.Error(w, "crypto", http.StatusBadRequest)
		return
	}
	nonce := make([]byte, aead.NonceSize())
	rand.Read(nonce)
	ad := []byte(strconv.FormatInt(ver, 10))
	writeJSON(w, http.StatusOK, pullResp{
		Status: "ok", Version: ver, EpgVer: epgVer, GenresVer: genresVer, WatchVer: watchVer, ServerPub: b64.EncodeToString(s.pub),
		Nonce: b64.EncodeToString(nonce), Box: b64.EncodeToString(aead.Seal(nil, nonce, payload, ad)),
	})
}

func (s *Server) pendingCountLocked() int {
	n := 0
	for _, d := range s.devices {
		if d.Status == "pending" {
			n++
		}
	}
	return n
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

// Status is a snapshot for the PC UI. State is included so the app can
// persist it; StateGen tells it when that is needed.
func (s *Server) Status() map[string]any {
	s.mu.Lock()
	defer s.mu.Unlock()
	devs := make([]Device, 0, len(s.devices))
	st := ServerState{Priv: b64.EncodeToString(s.priv)}
	for _, d := range s.devices {
		devs = append(devs, *d)
		if d.Status != "pending" {
			st.Devices = append(st.Devices, *d)
		}
	}
	sort.Slice(devs, func(i, j int) bool { return devs[i].Name < devs[j].Name })
	sort.Slice(st.Devices, func(i, j int) bool { return st.Devices[i].Pub < st.Devices[j].Pub })
	return map[string]any{
		"running": s.httpSrv != nil, "port": s.port, "addrs": lanAddrs(), "name": s.name,
		"version": s.version, "devices": devs, "state": st, "stateGen": s.stateGen,
		"snapshots": s.snapshotsLocked(),
	}
}

func lanAddrs() []string {
	var out []string
	ifs, _ := net.Interfaces()
	for _, i := range ifs {
		if i.Flags&net.FlagUp == 0 || i.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, _ := i.Addrs()
		for _, a := range addrs {
			if ip, ok := a.(*net.IPNet); ok && ip.IP.To4() != nil && ip.IP.IsPrivate() {
				out = append(out, ip.IP.String())
			}
		}
	}
	return out
}

// ---------------------------------------------------------------- client

// Found is a PC that answered discovery.
type Found struct {
	Addr string `json:"addr"` // ip:port
	Name string `json:"name"`
	Pub  string `json:"pub"`
}

// discoveryTargets: the global broadcast, each directed broadcast, and for
// a /24 broadcast (a.b.c.255) every host a.b.c.1–254 as well. Some routers
// and tablets drop broadcasts between Wi-Fi clients, while a direct packet
// to the PC always gets its answer; 254 tiny packets are cheap.
func discoveryTargets(extraBroadcasts []string) []net.IP {
	out := []net.IP{net.IPv4bcast.To4()}
	seen := map[string]bool{out[0].String(): true}
	add := func(ip net.IP) {
		if !seen[ip.String()] {
			seen[ip.String()] = true
			out = append(out, ip)
		}
	}
	for _, t := range extraBroadcasts {
		ip := net.ParseIP(t).To4()
		if ip == nil {
			continue
		}
		add(ip)
		if ip[3] == 255 {
			for h := 1; h <= 254; h++ {
				add(net.IPv4(ip[0], ip[1], ip[2], byte(h)).To4())
			}
		}
	}
	return out
}

// Discover asks the LAN for PCs (broadcast, plus every host on the app's
// /24 subnets, see discoveryTargets) and collects those that answer.
// extraBroadcasts are directed broadcast addresses (e.g. 192.168.1.255)
// supplied by the app, since some networks drop 255.255.255.255.
func Discover(extraBroadcasts []string, wait time.Duration) ([]Found, error) {
	c, err := net.ListenUDP("udp4", nil)
	if err != nil {
		return nil, err
	}
	defer c.Close()
	sent := 0
	for _, ip := range discoveryTargets(extraBroadcasts) {
		if _, err := c.WriteToUDP([]byte(discoverMsg), &net.UDPAddr{IP: ip, Port: DiscoveryPort}); err == nil {
			sent++
		}
	}
	if sent == 0 {
		return nil, errors.New("could not send discovery broadcast")
	}
	c.SetReadDeadline(time.Now().Add(wait))
	seen := map[string]bool{}
	var out []Found
	buf := make([]byte, 1024)
	for {
		n, from, err := c.ReadFromUDP(buf)
		if err != nil {
			break // deadline
		}
		var m struct {
			T    string `json:"t"`
			Port int    `json:"port"`
			Name string `json:"name"`
			Pub  string `json:"pub"`
		}
		if json.Unmarshal(buf[:n], &m) != nil || m.T != serverMsgType || m.Port <= 0 {
			continue
		}
		addr := net.JoinHostPort(from.IP.String(), strconv.Itoa(m.Port))
		if !seen[addr] {
			seen[addr] = true
			out = append(out, Found{Addr: addr, Name: m.Name, Pub: m.Pub})
		}
	}
	return out, nil
}

// PullRequest is what the Android app asks for.
type PullRequest struct {
	Addr      string `json:"addr"`
	Priv      string `json:"priv"`      // device private key (b64, 32 bytes)
	PinnedPub string `json:"pinnedPub"` // PC key learned on first contact ("" = trust first)
	Known     int64  `json:"known"`
	Wait      bool   `json:"wait"`
	Name      string `json:"name"`
	Snapshot  string `json:"snapshot,omitempty"` // device settings JSON, sent sealed to the pinned PC
	// PullGenres only: the collection and version this device already has.
	Base  string `json:"base,omitempty"`
	Since int64  `json:"since,omitempty"`
}

// PullResult: Status ok carries Payload; pending carries Code to show.
type PullResult struct {
	Status    string          `json:"status"` // ok | pending | denied | mismatch
	Code      string          `json:"code,omitempty"`
	Version   int64           `json:"version,omitempty"`
	EpgVer    int64           `json:"epgVersion,omitempty"`
	GenresVer int64           `json:"genresVersion,omitempty"`
	WatchVer  int64           `json:"watchedVersion,omitempty"`
	ServerPub string          `json:"serverPub,omitempty"`
	Payload   json.RawMessage `json:"payload,omitempty"`
}

var pullClient = &http.Client{
	Timeout:   longPollWait + 15*time.Second,
	Transport: &http.Transport{Proxy: nil, DialContext: (&net.Dialer{Timeout: 4 * time.Second}).DialContext},
}

func Pull(ctx context.Context, pr PullRequest) (*PullResult, error) {
	priv, err := b64.DecodeString(pr.Priv)
	if err != nil || len(priv) != 32 {
		return nil, errors.New("bad device key")
	}
	host, _, err := net.SplitHostPort(pr.Addr)
	if ip := net.ParseIP(host); err != nil || ip == nil || !(ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast()) {
		return nil, errors.New("sync is limited to PCs on the local network")
	}
	pub, err := pubFromPriv(priv)
	if err != nil {
		return nil, err
	}
	salt := make([]byte, 32)
	rand.Read(salt)
	up := ""
	if pr.Snapshot != "" && pr.PinnedPub != "" { // only ever to the PC we paired with
		if spub, err := b64.DecodeString(pr.PinnedPub); err == nil && len(spub) == 32 {
			if aead, err := sessionAEAD(priv, spub, salt); err == nil {
				nonce := make([]byte, aead.NonceSize())
				rand.Read(nonce)
				up = b64.EncodeToString(aead.Seal(nonce, nonce, []byte(pr.Snapshot), []byte("up")))
			}
		}
	}
	body, _ := json.Marshal(pullReq{Name: pr.Name, Pub: b64.EncodeToString(pub), Nonce: b64.EncodeToString(salt), Known: pr.Known, Wait: pr.Wait, Up: up})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "http://"+pr.Addr+"/v1/pull", bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := pullClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	var r pullResp
	if err := json.NewDecoder(io.LimitReader(resp.Body, 8<<20)).Decode(&r); err != nil {
		return nil, fmt.Errorf("bad answer from PC (HTTP %d)", resp.StatusCode)
	}
	spub, err := b64.DecodeString(r.ServerPub)
	if err != nil || len(spub) != 32 {
		return nil, errors.New("bad PC key")
	}
	if pr.PinnedPub != "" && pr.PinnedPub != r.ServerPub {
		return &PullResult{Status: "mismatch", ServerPub: r.ServerPub}, nil
	}
	out := &PullResult{Status: r.Status, ServerPub: r.ServerPub, Code: PairCode(pub, spub)}
	if r.Status != "ok" {
		return out, nil
	}
	nonce, err1 := b64.DecodeString(r.Nonce)
	box, err2 := b64.DecodeString(r.Box)
	aead, err3 := sessionAEAD(priv, spub, salt)
	if err1 != nil || err2 != nil || err3 != nil || len(nonce) != aead.NonceSize() {
		return nil, errors.New("bad encrypted answer from PC")
	}
	plain, err := aead.Open(nil, nonce, box, []byte(strconv.FormatInt(r.Version, 10)))
	if err != nil {
		return nil, errors.New("could not decrypt settings from PC")
	}
	if !json.Valid(plain) {
		return nil, errors.New("PC sent invalid settings")
	}
	out.Version, out.EpgVer, out.GenresVer, out.WatchVer, out.Payload = r.Version, r.EpgVer, r.GenresVer, r.WatchVer, plain
	return out, nil
}

// snapshot is what a device reported about its own settings. First is the
// first report since this PC app started (the device's state before this
// session changed it); Last is the latest.
type snapshot struct {
	First, Last string
	At          int64
}

func (s *Server) storeSnapshot(pub string, cpub, salt []byte, up string) {
	sealed, err := b64.DecodeString(up)
	if err != nil || len(sealed) > 4<<20 {
		return
	}
	aead, err := sessionAEAD(s.priv, cpub, salt)
	if err != nil || len(sealed) < aead.NonceSize() {
		return
	}
	ns := aead.NonceSize()
	plain, err := aead.Open(nil, sealed[:ns], sealed[ns:], []byte("up"))
	if err != nil || !json.Valid(plain) {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	sn := s.snaps[pub]
	if sn == nil {
		sn = &snapshot{First: string(plain)}
		s.snaps[pub] = sn
	}
	sn.Last, sn.At = string(plain), time.Now().Unix()
}

func (s *Server) snapshotsLocked() map[string]map[string]any {
	out := map[string]map[string]any{}
	for pub, sn := range s.snaps {
		out[pub] = map[string]any{"first": sn.First, "last": sn.Last, "at": sn.At}
	}
	return out
}
