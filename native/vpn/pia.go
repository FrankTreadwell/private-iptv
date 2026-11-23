package vpn

// PIA control-plane: login token, server list, WireGuard key registration.
// These calls establish the tunnel, so by necessity they run over the normal
// network. They only ever talk to PIA; no IPTV traffic goes through here.

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	_ "embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"mime/multipart"
	"net"
	"net/http"
	"net/url"
	"sort"
	"strings"
	"sync"
	"time"

	"golang.org/x/crypto/curve25519"
)

// PIA's root CA for the WireGuard API on port 1337, from
// https://github.com/pia-foss/manual-connections (ca.rsa.4096.crt).
//
//go:embed ca.rsa.4096.crt
var piaCA []byte

const (
	tokenURL      = "https://www.privateinternetaccess.com/api/client/v2/token"
	serverListURL = "https://serverlist.piaservers.net/vpninfo/servers/v6"
	wgAPIPort     = "1337"
)

// controlClient deliberately ignores any system/env proxy.
var controlClient = &http.Client{
	Timeout:   20 * time.Second,
	Transport: &http.Transport{Proxy: nil, TLSHandshakeTimeout: 10 * time.Second, ForceAttemptHTTP2: true},
}

type WGServer struct {
	IP string `json:"ip"`
	CN string `json:"cn"`
}

type Region struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Country     string `json:"country"`
	Geo         bool   `json:"geo"`
	Offline     bool   `json:"offline"`
	PortForward bool   `json:"port_forward"`
	Servers     struct {
		WG []WGServer `json:"wg"`
	} `json:"servers"`
}

// FetchRegions downloads PIA's server list and returns online regions that
// offer WireGuard, sorted by name.
func FetchRegions(ctx context.Context) ([]Region, error) {
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, serverListURL, nil)
	resp, err := controlClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("fetch PIA server list: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("fetch PIA server list: HTTP %d", resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return nil, fmt.Errorf("read PIA server list: %w", err)
	}
	// The payload is JSON followed by a newline and a signature.
	if i := bytes.IndexByte(body, '\n'); i > 0 {
		body = body[:i]
	}
	var sl struct {
		Regions []Region `json:"regions"`
	}
	if err := json.Unmarshal(body, &sl); err != nil {
		return nil, fmt.Errorf("parse PIA server list: %w", err)
	}
	out := sl.Regions[:0]
	for _, r := range sl.Regions {
		if !r.Offline && len(r.Servers.WG) > 0 {
			out = append(out, r)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	if len(out) == 0 {
		return nil, errors.New("PIA server list contained no WireGuard regions")
	}
	return out, nil
}

var ErrBadCredentials = errors.New("PIA rejected the username or password")

// GetToken exchanges PIA credentials for an auth token (valid ~24h).
func GetToken(ctx context.Context, user, pass string) (string, error) {
	var buf bytes.Buffer
	mw := multipart.NewWriter(&buf)
	_ = mw.WriteField("username", user)
	_ = mw.WriteField("password", pass)
	_ = mw.Close()
	req, _ := http.NewRequestWithContext(ctx, http.MethodPost, tokenURL, &buf)
	req.Header.Set("Content-Type", mw.FormDataContentType())
	resp, err := controlClient.Do(req)
	if err != nil {
		return "", fmt.Errorf("PIA login: %w", err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		return "", ErrBadCredentials
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("PIA login: HTTP %d", resp.StatusCode)
	}
	var tr struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(body, &tr); err != nil || tr.Token == "" {
		return "", errors.New("PIA login: no token in response")
	}
	return tr.Token, nil
}

type addKeyResp struct {
	Status     string   `json:"status"`
	Message    string   `json:"message"`
	ServerKey  string   `json:"server_key"`
	ServerPort int      `json:"server_port"`
	ServerIP   string   `json:"server_ip"`
	ServerVIP  string   `json:"server_vip"`
	PeerIP     string   `json:"peer_ip"`
	DNSServers []string `json:"dns_servers"`
}

var errTokenRejected = errors.New("PIA token rejected")

// addKey registers our WireGuard public key with a PIA server. The TLS
// connection is pinned to PIA's CA and the server's CN.
func addKey(ctx context.Context, srv WGServer, token string, pub [32]byte) (*addKeyResp, error) {
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(piaCA) {
		return nil, errors.New("embedded PIA CA is invalid")
	}
	tlsCfg := &tls.Config{
		MinVersion: tls.VersionTLS12,
		ServerName: srv.CN,
		// PIA's API certificates carry the hostname only in the CN, which Go's
		// default verifier no longer accepts. We verify the chain against the
		// pinned PIA CA ourselves and then check the CN.
		InsecureSkipVerify: true,
		VerifyConnection: func(cs tls.ConnectionState) error {
			if len(cs.PeerCertificates) == 0 {
				return errors.New("PIA server presented no certificate")
			}
			leaf := cs.PeerCertificates[0]
			inter := x509.NewCertPool()
			for _, c := range cs.PeerCertificates[1:] {
				inter.AddCert(c)
			}
			if _, err := leaf.Verify(x509.VerifyOptions{
				Roots:         pool,
				Intermediates: inter,
				KeyUsages:     []x509.ExtKeyUsage{x509.ExtKeyUsageAny},
			}); err != nil {
				return fmt.Errorf("PIA certificate not signed by PIA CA: %w", err)
			}
			if leaf.Subject.CommonName != srv.CN && leaf.VerifyHostname(srv.CN) != nil {
				return fmt.Errorf("PIA certificate is for %q, expected %q", leaf.Subject.CommonName, srv.CN)
			}
			return nil
		},
	}
	tr := &http.Transport{
		Proxy:           nil,
		TLSClientConfig: tlsCfg,
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			d := net.Dialer{Timeout: 8 * time.Second}
			return d.DialContext(ctx, "tcp4", net.JoinHostPort(srv.IP, wgAPIPort))
		},
	}
	defer tr.CloseIdleConnections()
	cl := &http.Client{Transport: tr, Timeout: 15 * time.Second}

	q := url.Values{}
	q.Set("pt", token)
	q.Set("pubkey", base64.StdEncoding.EncodeToString(pub[:]))
	u := "https://" + srv.CN + ":" + wgAPIPort + "/addKey?" + q.Encode()
	req, _ := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	resp, err := cl.Do(req)
	if err != nil {
		return nil, fmt.Errorf("PIA addKey (%s): %w", srv.CN, err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		return nil, errTokenRejected
	}
	var ak addKeyResp
	if err := json.Unmarshal(body, &ak); err != nil {
		return nil, fmt.Errorf("PIA addKey (%s): HTTP %d, bad response", srv.CN, resp.StatusCode)
	}
	if ak.Status != "OK" {
		if strings.Contains(strings.ToLower(ak.Message), "token") {
			return nil, errTokenRejected
		}
		return nil, fmt.Errorf("PIA addKey (%s): %s %s", srv.CN, ak.Status, ak.Message)
	}
	if ak.ServerKey == "" || ak.PeerIP == "" || ak.ServerPort == 0 {
		return nil, fmt.Errorf("PIA addKey (%s): incomplete response", srv.CN)
	}
	if ak.ServerIP == "" {
		ak.ServerIP = srv.IP
	}
	return &ak, nil
}

func genKeyPair() (priv, pub [32]byte, err error) {
	if _, err = rand.Read(priv[:]); err != nil {
		return
	}
	priv[0] &= 248
	priv[31] = (priv[31] & 127) | 64
	p, err := curve25519.X25519(priv[:], curve25519.Basepoint)
	if err != nil {
		return
	}
	copy(pub[:], p)
	return
}

// pickRegion returns the requested region, or for "" / "auto" the region whose
// WireGuard API endpoint answers a TCP connect fastest.
func pickRegion(ctx context.Context, regions []Region, want string) (Region, error) {
	if want != "" && want != "auto" {
		for _, r := range regions {
			if r.ID == want {
				return r, nil
			}
		}
		return Region{}, fmt.Errorf("PIA region %q not found or offline", want)
	}
	type res struct {
		idx int
		rtt time.Duration
	}
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	results := make(chan res, len(regions))
	var wg sync.WaitGroup
	for i, r := range regions {
		if r.Geo { // prefer physical locations for auto
			continue
		}
		wg.Add(1)
		go func(i int, ip string) {
			defer wg.Done()
			start := time.Now()
			var d net.Dialer
			c, err := d.DialContext(ctx, "tcp4", net.JoinHostPort(ip, wgAPIPort))
			if err != nil {
				return
			}
			c.Close()
			results <- res{i, time.Since(start)}
		}(i, r.Servers.WG[0].IP)
	}
	wg.Wait()
	close(results)
	best := -1
	var bestRTT time.Duration
	for r := range results {
		if best < 0 || r.rtt < bestRTT {
			best, bestRTT = r.idx, r.rtt
		}
	}
	if best < 0 {
		return Region{}, errors.New("no PIA region reachable (is the network up?)")
	}
	return regions[best], nil
}
