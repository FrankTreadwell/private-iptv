package vpn

import (
	"net/http"
	"net/url"
	"strconv"
	"testing"
)

// http://user:pass@host links must keep their credentials through the gateway,
// including for relative HLS segments resolved against them.
func TestGatewayKeepsUserinfo(t *testing.T) {
	gw := &Gateway{Port: 1234, Token: "tok"}
	up, _ := url.Parse("http://bob:p%40ss%2Fw@iptv.example:8080/live/list.m3u8?x=1")
	wrapped := gw.wrapPrefix("g", up)
	want := "http://127.0.0.1:1234/g/tok/http/bob:p%40ss%2Fw@iptv.example:8080/live/list.m3u8?x=1"
	if wrapped != want {
		t.Fatalf("wrap:\n got %s\nwant %s", wrapped, want)
	}
	wu, _ := url.Parse(wrapped)
	back, err := parseUpstream(wu.EscapedPath()[len("/g/tok/"):], wu.RawQuery)
	if err != nil {
		t.Fatal(err)
	}
	if pw, _ := back.User.Password(); back.User.Username() != "bob" || pw != "p@ss/w" || back.Host != "iptv.example:8080" {
		t.Fatalf("round trip lost credentials: %#v", back)
	}
	req, _ := http.NewRequest("GET", back.String(), nil)
	if req.URL.User == nil {
		t.Fatal("request has no userinfo for Basic auth")
	}
	seg := back.ResolveReference(&url.URL{Path: "seg1.ts"})
	if seg.User == nil {
		t.Fatal("relative segment lost credentials")
	}
	if _, err := parseUpstream("ftp/x/y", ""); err == nil {
		t.Fatal("non-http scheme accepted")
	}
}

// With no tunnel, nothing may be fetched: the gateway must refuse every route.
func TestGatewayFailsClosedWithoutTunnel(t *testing.T) {
	m := NewManager()
	gw, err := newGateway(m)
	if err != nil {
		t.Fatal(err)
	}
	m.gw.Store(gw)
	base := "http://127.0.0.1:" + strconv.Itoa(gw.Port)
	up, _ := url.Parse("http://example.com/live.m3u8")

	cases := []struct {
		name string
		req  func() *http.Request
		want int
	}{
		{"stream route, valid token", func() *http.Request { r, _ := http.NewRequest("GET", gw.Wrap(up), nil); return r }, 503},
		{"fetch route, valid token", func() *http.Request { r, _ := http.NewRequest("GET", gw.wrapPrefix("f", up), nil); return r }, 503},
		{"bad token", func() *http.Request {
			r, _ := http.NewRequest("GET", base+"/g/deadbeef/http/example.com/", nil)
			return r
		}, 403},
	}
	cl := &http.Client{Transport: &http.Transport{Proxy: nil}}
	for _, c := range cases {
		resp, err := cl.Do(c.req())
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		resp.Body.Close()
		if resp.StatusCode != c.want {
			t.Errorf("%s: got %d want %d", c.name, resp.StatusCode, c.want)
		}
	}

	// Forward-proxy mode: unauthenticated -> 407, authenticated -> 503 (no tunnel).
	pu, _ := url.Parse(base)
	pcl := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(pu)}}
	resp, err := pcl.Get("http://example.com/")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusProxyAuthRequired {
		t.Errorf("unauthenticated proxy: got %d want 407", resp.StatusCode)
	}
	pu.User = url.UserPassword("iptv", gw.Token)
	pcl = &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(pu)}}
	resp, err = pcl.Get("http://example.com/")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusServiceUnavailable {
		t.Errorf("authenticated proxy without tunnel: got %d want 503", resp.StatusCode)
	}
}
