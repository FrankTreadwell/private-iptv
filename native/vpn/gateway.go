package vpn

// Gateway: a loopback-only HTTP server that is the player's ONLY way to reach
// the network. Every upstream byte is fetched with tunnel.dial; there is no
// code path here that touches the host network stack. If the tunnel is not
// verified-healthy, every request fails with 503 and open streams are cut.
//
// Routes (token = random per-process secret):
//   GET /g/<token>/<scheme>/<host[:port]>/<path>?<q>  stream; HLS playlists are
//                                                     rewritten so every URI
//                                                     points back here
//   GET /f/<token>/<scheme>/<host[:port]>/<path>?<q>  raw fetch (M3U lists, logos)
//   Forward-proxy mode (absolute-form + CONNECT, Basic auth iptv:<token>) as a
//   second line of defence for any URL the player opens that we didn't rewrite.

import (
	"bufio"
	"bytes"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"
)

// A media-player agent: many IPTV panels (often behind Cloudflare) reject
// browser and library agents on their API/playlist endpoints.
const defaultUA = "VLC/3.0.21 LibVLC/3.0.21"

var passReqHeaders = []string{
	"User-Agent", "Range", "Accept", "Accept-Language", "Referer", "Origin",
	"Cookie", "Authorization", "If-Range", "If-None-Match", "If-Modified-Since",
}

var passRespHeaders = []string{
	"Content-Type", "Content-Length", "Content-Range", "Accept-Ranges",
	"Cache-Control", "Expires", "Last-Modified", "Etag", "Content-Disposition",
}

var bufPool = sync.Pool{New: func() any { b := make([]byte, 128<<10); return &b }}

type Gateway struct {
	m          *Manager
	Port       int
	Token      string
	self       []string
	authHeader string
	srv        *http.Server
}

func newGateway(m *Manager) (*Gateway, error) {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, fmt.Errorf("start local gateway: %w", err)
	}
	var tb [16]byte
	if _, err := rand.Read(tb[:]); err != nil {
		ln.Close()
		return nil, err
	}
	g := &Gateway{m: m, Port: ln.Addr().(*net.TCPAddr).Port, Token: hex.EncodeToString(tb[:])}
	p := strconv.Itoa(g.Port)
	g.self = []string{"127.0.0.1:" + p, "localhost:" + p}
	g.authHeader = "Basic " + base64.StdEncoding.EncodeToString([]byte("iptv:"+g.Token))
	g.srv = &http.Server{Handler: g, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 120 * time.Second}
	go g.srv.Serve(ln)
	return g, nil
}

func (g *Gateway) isSelf(host string) bool {
	for _, s := range g.self {
		if strings.EqualFold(host, s) {
			return true
		}
	}
	return false
}

// Wrap converts an upstream http(s) URL to a gateway URL.
func (g *Gateway) Wrap(u *url.URL) string { return g.wrapPrefix("g", u) }

func (g *Gateway) wrapPrefix(kind string, u *url.URL) string {
	p := u.EscapedPath()
	if p == "" {
		p = "/"
	}
	if u.RawQuery != "" {
		p += "?" + u.RawQuery
	}
	host := u.Host
	if u.User != nil {
		// Keep http://user:pass@host credentials so relative HLS segments of an
		// authenticated stream are fetched with the same Basic auth.
		host = u.User.String() + "@" + host
	}
	return "http://127.0.0.1:" + strconv.Itoa(g.Port) + "/" + kind + "/" + g.Token + "/" + u.Scheme + "/" + host + p
}

func (g *Gateway) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method == http.MethodConnect {
		if g.proxyAuthed(w, r) {
			g.connect(w, r)
		}
		return
	}
	if r.URL.IsAbs() && !g.isSelf(r.URL.Host) {
		if !g.proxyAuthed(w, r) {
			return
		}
		if r.URL.Scheme != "http" && r.URL.Scheme != "https" {
			http.Error(w, "unsupported scheme", http.StatusBadRequest)
			return
		}
		g.forward(w, r, r.URL, true)
		return
	}

	p := r.URL.EscapedPath()
	var rewrite bool
	switch {
	case g.hasRoute(p, "g"):
		rewrite = true
	case g.hasRoute(p, "f"):
	default:
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	u, err := parseUpstream(p[len("/g/")+len(g.Token)+1:], r.URL.RawQuery)
	if err != nil {
		http.Error(w, "bad upstream URL", http.StatusBadRequest)
		return
	}
	g.forward(w, r, u, rewrite)
}

// parseUpstream turns "<scheme>/<[userinfo@]host>/<path>" back into a URL.
// Userinfo (http://user:pass@host) becomes Basic auth on the upstream request.
func parseUpstream(p, rawQuery string) (*url.URL, error) {
	scheme, rest, _ := strings.Cut(p, "/")
	host, path, _ := strings.Cut(rest, "/")
	if (scheme != "http" && scheme != "https") || host == "" {
		return nil, errors.New("bad upstream URL")
	}
	u, err := url.Parse(scheme + "://" + host + "/" + path)
	if err != nil || u.Host == "" {
		return nil, errors.New("bad upstream URL")
	}
	u.RawQuery = rawQuery
	return u, nil
}

func (g *Gateway) hasRoute(p, kind string) bool {
	pre := "/" + kind + "/"
	if !strings.HasPrefix(p, pre) || len(p) < len(pre)+len(g.Token)+1 {
		return false
	}
	tok := p[len(pre) : len(pre)+len(g.Token)]
	return subtle.ConstantTimeCompare([]byte(tok), []byte(g.Token)) == 1 && p[len(pre)+len(g.Token)] == '/'
}

func (g *Gateway) proxyAuthed(w http.ResponseWriter, r *http.Request) bool {
	if subtle.ConstantTimeCompare([]byte(r.Header.Get("Proxy-Authorization")), []byte(g.authHeader)) == 1 {
		return true
	}
	w.Header().Set("Proxy-Authenticate", `Basic realm="iptv"`)
	http.Error(w, "proxy auth required", http.StatusProxyAuthRequired)
	return false
}

func (g *Gateway) forward(w http.ResponseWriter, r *http.Request, u *url.URL, rewrite bool) {
	t := g.m.activeTunnel()
	if t == nil {
		w.Header().Set("X-Iptv-Gateway", "down")
		http.Error(w, "VPN tunnel is not up; refusing to fetch", http.StatusServiceUnavailable)
		return
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	stop := context.AfterFunc(t.ctx, cancel) // kill switch: tunnel down => stream dies
	defer stop()

	req, err := http.NewRequestWithContext(ctx, r.Method, u.String(), nil)
	if err != nil {
		http.Error(w, "bad upstream URL", http.StatusBadRequest)
		return
	}
	for _, h := range passReqHeaders {
		if v := r.Header.Values(h); len(v) > 0 {
			req.Header[h] = v
		}
	}
	if req.Header.Get("User-Agent") == "" {
		req.Header.Set("User-Agent", defaultUA)
	}
	resp, err := t.client.Do(req)
	if err != nil {
		http.Error(w, "upstream error via VPN: "+err.Error(), http.StatusBadGateway)
		return
	}
	defer resp.Body.Close()

	br := bufio.NewReaderSize(resp.Body, 64<<10)
	if rewrite && r.Method == http.MethodGet && resp.StatusCode/100 == 2 && isPlaylist(resp, br) {
		body, err := io.ReadAll(io.LimitReader(br, 32<<20))
		if err != nil {
			http.Error(w, "upstream read error", http.StatusBadGateway)
			return
		}
		out := rewritePlaylist(body, resp.Request.URL, g.Wrap)
		w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		w.Header().Set("Cache-Control", "no-cache")
		w.Header().Set("Content-Length", strconv.Itoa(len(out)))
		w.WriteHeader(resp.StatusCode)
		w.Write(out)
		return
	}

	for _, h := range passRespHeaders {
		if v := resp.Header.Values(h); len(v) > 0 {
			w.Header()[h] = v
		}
	}
	w.WriteHeader(resp.StatusCode)
	if r.Method == http.MethodHead {
		return
	}
	fl, _ := w.(http.Flusher)
	bp := bufPool.Get().(*[]byte)
	defer bufPool.Put(bp)
	buf := *bp
	for {
		n, rerr := br.Read(buf)
		if n > 0 {
			if _, werr := w.Write(buf[:n]); werr != nil {
				return
			}
			if fl != nil && br.Buffered() == 0 {
				fl.Flush()
			}
		}
		if rerr != nil {
			return
		}
	}
}

func isPlaylist(resp *http.Response, br *bufio.Reader) bool {
	ct := strings.ToLower(resp.Header.Get("Content-Type"))
	if strings.Contains(ct, "mpegurl") {
		return true
	}
	if strings.HasSuffix(strings.ToLower(resp.Request.URL.Path), ".m3u8") {
		return true
	}
	head, _ := br.Peek(10)
	head = bytes.TrimPrefix(head, utf8BOM)
	return bytes.HasPrefix(head, []byte("#EXTM3U"))
}

func (g *Gateway) connect(w http.ResponseWriter, r *http.Request) {
	t := g.m.activeTunnel()
	if t == nil {
		w.Header().Set("X-Iptv-Gateway", "down")
		http.Error(w, "VPN tunnel is not up", http.StatusServiceUnavailable)
		return
	}
	hj, ok := w.(http.Hijacker)
	if !ok {
		http.Error(w, "hijack unsupported", http.StatusInternalServerError)
		return
	}
	dctx, dcancel := context.WithTimeout(t.ctx, 15*time.Second)
	up, err := t.dial(dctx, r.Host)
	dcancel()
	if err != nil {
		http.Error(w, "upstream dial via VPN failed", http.StatusBadGateway)
		return
	}
	cc, rw, err := hj.Hijack()
	if err != nil {
		up.Close()
		return
	}
	closeBoth := func() { cc.Close(); up.Close() }
	stop := context.AfterFunc(t.ctx, closeBoth)
	defer stop()
	defer closeBoth()
	if _, err := cc.Write([]byte("HTTP/1.1 200 Connection Established\r\n\r\n")); err != nil {
		return
	}
	go func() {
		io.Copy(up, rw.Reader) // drains bufio first, then the raw conn
		closeBoth()
	}()
	io.Copy(cc, up)
}
