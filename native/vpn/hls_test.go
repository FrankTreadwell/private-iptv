package vpn

import (
	"net/url"
	"strings"
	"testing"
)

func TestRewritePlaylist(t *testing.T) {
	g := &Gateway{Port: 4000, Token: "tok"}
	base, _ := url.Parse("https://cdn.example.com/live/ch1/index.m3u8?s=1")
	in := "\xEF\xBB\xBF#EXTM3U\r\n" +
		"#EXT-X-KEY:METHOD=AES-128,URI=\"key.bin?k=2\"\r\n" +
		"#EXT-X-MEDIA:TYPE=AUDIO,URI=\"/audio/a.m3u8\"\n" +
		"#EXTINF:6.0,\n" +
		"seg-001.ts\n" +
		"http://other.example.net:8080/x/seg 2.ts\n" +
		"#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI=\"skd://abc\"\n"
	out := string(rewritePlaylist([]byte(in), base, g.Wrap))

	want := []string{
		`URI="http://127.0.0.1:4000/g/tok/https/cdn.example.com/live/ch1/key.bin?k=2"`,
		`URI="http://127.0.0.1:4000/g/tok/https/cdn.example.com/audio/a.m3u8"`,
		"\nhttp://127.0.0.1:4000/g/tok/https/cdn.example.com/live/ch1/seg-001.ts\n",
		"\nhttp://127.0.0.1:4000/g/tok/http/other.example.net:8080/x/seg%202.ts\n",
		`URI="skd://abc"`,
	}
	for _, w := range want {
		if !strings.Contains(out, w) {
			t.Errorf("missing %q in:\n%s", w, out)
		}
	}
	if strings.Contains(out, "\r") || strings.HasPrefix(out, "\xEF") {
		t.Errorf("CR or BOM not stripped")
	}
	for _, line := range strings.Split(out, "\n") {
		if line != "" && !strings.HasPrefix(line, "#") && !strings.HasPrefix(line, "http://127.0.0.1:4000/") {
			t.Errorf("segment line escaped the gateway: %q", line)
		}
	}
}

func TestHasRoute(t *testing.T) {
	g := &Gateway{Token: "abcd"}
	cases := map[string]bool{
		"/g/abcd/https/h/p": true,
		"/f/abcd/http/h/":   true,
		"/g/abce/https/h/p": false,
		"/g/abcd":           false,
		"/g/abcdX/https/h":  false,
	}
	for p, want := range cases {
		kind := p[1:2]
		if got := g.hasRoute(p, kind); got != want {
			t.Errorf("hasRoute(%q)=%v want %v", p, got, want)
		}
	}
}
