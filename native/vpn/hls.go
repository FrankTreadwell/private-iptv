package vpn

import (
	"bytes"
	"net/url"
	"regexp"
)

var (
	utf8BOM = []byte{0xEF, 0xBB, 0xBF}
	uriAttr = regexp.MustCompile(`URI="([^"]*)"`)
)

// rewritePlaylist rewrites every URI in an HLS playlist (segment lines and
// URI="..." attributes of EXT-X-KEY / MAP / MEDIA / I-FRAME / PART / ...) to
// absolute gateway URLs, resolved against the playlist's final URL (after
// redirects). Non-http(s) URIs (e.g. data:, skd:) are left unchanged; the
// player's protocol whitelist rejects anything network-capable among them.
func rewritePlaylist(body []byte, base *url.URL, wrap func(*url.URL) string) []byte {
	body = bytes.TrimPrefix(body, utf8BOM)
	var out bytes.Buffer
	out.Grow(len(body) + len(body)/2)
	resolve := func(ref string) string {
		r, err := url.Parse(ref)
		if err != nil {
			return ref
		}
		abs := base.ResolveReference(r)
		if abs.Scheme != "http" && abs.Scheme != "https" {
			return ref
		}
		return wrap(abs)
	}
	for len(body) > 0 {
		var line []byte
		if i := bytes.IndexByte(body, '\n'); i >= 0 {
			line, body = body[:i], body[i+1:]
		} else {
			line, body = body, nil
		}
		line = bytes.TrimRight(line, "\r")
		t := bytes.TrimSpace(line)
		switch {
		case len(t) == 0:
		case t[0] == '#':
			out.Write(uriAttr.ReplaceAllFunc(line, func(m []byte) []byte {
				return []byte(`URI="` + resolve(string(m[5:len(m)-1])) + `"`)
			}))
		default:
			out.WriteString(resolve(string(t)))
		}
		out.WriteByte('\n')
	}
	return out.Bytes()
}
