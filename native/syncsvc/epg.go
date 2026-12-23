package syncsvc

// Guide (EPG) sharing: the PC already downloads and parses the XMLTV guides,
// so phones/TVs fetch the finished, compact guide from it instead of
// repeating that heavy work on a weak device. Same pairing and encryption as
// settings; the body is gzip-compressed, then sealed. The movie genres the PC
// looked up (/v1/genres) travel the same way.

import (
	"bytes"
	"compress/gzip"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strconv"
	"time"
)

// shared is one finished result offered to devices.
type shared struct {
	blob []byte // gzip of the JSON
	ver  int64
}

func gzipped(b []byte) []byte {
	var buf bytes.Buffer
	zw, _ := gzip.NewWriterLevel(&buf, gzip.BestSpeed)
	zw.Write(b)
	zw.Close()
	return buf.Bytes()
}

// PublishGenres stores the movie genres and wakes long-polling devices. The
// version is a time, so it also differs after the PC app restarts.
func (s *Server) PublishGenres(genresJSON []byte) {
	blob := gzipped(genresJSON)
	s.mu.Lock()
	defer s.mu.Unlock()
	s.genres = shared{blob, max(s.genres.ver+1, time.Now().UnixMilli())}
	s.version++
	close(s.changed)
	s.changed = make(chan struct{})
}

type epgReq struct {
	Pub   string `json:"pub"`
	Nonce string `json:"nonce"`
}

// PublishEPG stores the latest guide JSON (as produced by the VPN core) and
// wakes long-polling devices so they fetch it.
func (s *Server) PublishEPG(guideJSON []byte) {
	blob := gzipped(guideJSON)
	s.mu.Lock()
	defer s.mu.Unlock()
	s.epg = shared{blob, s.epg.ver + 1}
	s.version++
	close(s.changed)
	s.changed = make(chan struct{})
}

func (s *Server) handleEPG(w http.ResponseWriter, r *http.Request) {
	s.serveShared(w, r, "epg", &s.epg)
}
func (s *Server) handleGenres(w http.ResponseWriter, r *http.Request) {
	s.serveShared(w, r, "genres", &s.genres)
}

// serveShared serves a sealed result to approved devices.
// Response body: nonce || XChaCha20-Poly1305(gzip(json)); version in a header.
func (s *Server) serveShared(w http.ResponseWriter, r *http.Request, kind string, from *shared) {
	if r.Method != http.MethodPost {
		http.Error(w, "method", http.StatusMethodNotAllowed)
		return
	}
	var req epgReq
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&req); err != nil {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	cpub, err1 := b64.DecodeString(req.Pub)
	salt, err2 := b64.DecodeString(req.Nonce)
	if err1 != nil || err2 != nil || len(cpub) != 32 || len(salt) < 16 || len(salt) > 64 {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	s.mu.Lock()
	d := s.devices[req.Pub]
	approved := d != nil && d.Status == "approved"
	blob, ver := from.blob, from.ver
	s.mu.Unlock()
	if !approved {
		http.Error(w, "not approved", http.StatusForbidden)
		return
	}
	if blob == nil {
		w.WriteHeader(http.StatusNoContent) // PC has none yet
		return
	}
	aead, err := sessionAEAD(s.priv, cpub, salt)
	if err != nil {
		http.Error(w, "crypto", http.StatusBadRequest)
		return
	}
	nonce := make([]byte, aead.NonceSize())
	rand.Read(nonce)
	out := aead.Seal(nonce, nonce, blob, []byte(kind+strconv.FormatInt(ver, 10)))
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("X-Epg-Version", strconv.FormatInt(ver, 10))
	w.Header().Set("Content-Length", strconv.Itoa(len(out)))
	w.Write(out)
}

var epgClient = &http.Client{
	Timeout:   2 * time.Minute,
	Transport: &http.Transport{Proxy: nil, DialContext: (&net.Dialer{Timeout: 4 * time.Second}).DialContext},
}

// PullEPG fetches and decrypts the PC's guide. Returns (nil, 0, nil) when
// the PC has no guide yet.
func PullEPG(ctx context.Context, pr PullRequest) ([]byte, int64, error) {
	return pullShared(ctx, pr, "epg")
}

// PullGenres is the same for the movie genres.
func PullGenres(ctx context.Context, pr PullRequest) ([]byte, int64, error) {
	return pullShared(ctx, pr, "genres")
}

func pullShared(ctx context.Context, pr PullRequest, kind string) ([]byte, int64, error) {
	priv, err := b64.DecodeString(pr.Priv)
	if err != nil || len(priv) != 32 {
		return nil, 0, errors.New("bad device key")
	}
	if pr.PinnedPub == "" {
		return nil, 0, errors.New("not paired with a PC yet")
	}
	spub, err := b64.DecodeString(pr.PinnedPub)
	if err != nil || len(spub) != 32 {
		return nil, 0, errors.New("bad PC key")
	}
	host, _, err := net.SplitHostPort(pr.Addr)
	if ip := net.ParseIP(host); err != nil || ip == nil || !(ip.IsPrivate() || ip.IsLoopback() || ip.IsLinkLocalUnicast()) {
		return nil, 0, errors.New("sync is limited to PCs on the local network")
	}
	pub, err := pubFromPriv(priv)
	if err != nil {
		return nil, 0, err
	}
	salt := make([]byte, 32)
	rand.Read(salt)
	body, _ := json.Marshal(epgReq{Pub: b64.EncodeToString(pub), Nonce: b64.EncodeToString(salt)})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "http://"+pr.Addr+"/v1/"+kind, bytes.NewReader(body))
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := epgClient.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNoContent {
		return nil, 0, nil
	}
	if resp.StatusCode != http.StatusOK {
		return nil, 0, fmt.Errorf("PC answered HTTP %d", resp.StatusCode)
	}
	ver, _ := strconv.ParseInt(resp.Header.Get("X-Epg-Version"), 10, 64)
	sealed, err := io.ReadAll(io.LimitReader(resp.Body, 512<<20))
	if err != nil {
		return nil, 0, err
	}
	// The PC key is pinned, so a successful Open proves the guide came from it.
	aead, err := sessionAEAD(priv, spub, salt)
	if err != nil || len(sealed) < aead.NonceSize() {
		return nil, 0, errors.New("bad " + kind + " from PC")
	}
	ns := aead.NonceSize()
	gz, err := aead.Open(nil, sealed[:ns], sealed[ns:], []byte(kind+strconv.FormatInt(ver, 10)))
	if err != nil {
		return nil, 0, errors.New("could not decrypt " + kind + " from PC")
	}
	zr, err := gzip.NewReader(bytes.NewReader(gz))
	if err != nil {
		return nil, 0, err
	}
	plain, err := io.ReadAll(io.LimitReader(zr, 1<<30))
	if err != nil {
		return nil, 0, err
	}
	return plain, ver, nil
}
