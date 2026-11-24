package vpn

// Pin-only guide sources. A source that is in the request only because the
// user pinned some channels to it (EpgRequest.MapOnly) is read with a fast
// byte scanner that decodes just the <programme> elements of those channels,
// and the result is cached. This is what makes a huge merged guide such as
// epgshare01's ALL_SOURCES (~200 MB gzipped, ~2.5 GB of XML) usable for a
// handful of corrected channels: it is never parsed as a whole guide, and it
// is downloaded at most every pinnedTTL (or when a new channel is pinned).

import (
	"bufio"
	"bytes"
	"context"
	"html"
	"io"
	"strings"
	"sync"
	"time"
)

const (
	pinnedTTL      = 11 * time.Hour // guide refresh runs every 6 h: reuse every other time
	pinnedTimeout  = 12 * time.Minute
	pinnedKeepPast = 6 * time.Hour
)

type pinnedEntry struct {
	ids     map[string]bool      // lower-case channel ids the scan looked for
	progs   map[string][]epgProg // lower-case id -> programmes found
	fetched time.Time
}

var (
	pinnedMu    sync.Mutex
	pinnedCache = map[string]*pinnedEntry{}
)

// covers reports whether the entry is fresh and was scanned for every id.
func (e *pinnedEntry) covers(want map[string]bool, now time.Time) bool {
	if e == nil || now.Sub(e.fetched) > pinnedTTL {
		return false
	}
	for id := range want {
		if !e.ids[id] {
			return false
		}
	}
	return true
}

// loadPinnedSource adds the pinned channels of map-only source u to b.
func loadPinnedSource(ctx context.Context, t *tunnel, u string, b *epgBuilder) (int, int, error) {
	want := map[string]bool{}
	for id := range b.forced[u] {
		want[id] = true
	}
	if len(want) == 0 {
		return 0, 0, nil
	}
	pinnedMu.Lock()
	e := pinnedCache[u]
	pinnedMu.Unlock()
	if !e.covers(want, time.Now()) {
		// Also look for the ids cached before, so pinning one more channel
		// does not drop the others from the cache.
		if e != nil && time.Since(e.fetched) <= pinnedTTL {
			for id := range e.ids {
				want[id] = true
			}
		}
		ctx, cancel := context.WithTimeout(ctx, pinnedTimeout)
		defer cancel()
		r, closeFn, err := openGuide(ctx, t, u)
		if err != nil {
			return 0, 0, err
		}
		progs, err := scanPinnedProgrammes(r, want, time.Now().Add(-pinnedKeepPast).Unix())
		closeFn()
		if err != nil {
			return 0, 0, err
		}
		e = &pinnedEntry{ids: want, progs: progs, fetched: time.Now()}
		pinnedMu.Lock()
		pinnedCache[u] = e
		pinnedMu.Unlock()
	}
	ch, pr := b.addPinned(u, e)
	return ch, pr, nil
}

// addPinned copies the cached programmes of the source's pinned channels
// into the builder's time window.
func (b *epgBuilder) addPinned(src string, e *pinnedEntry) (channels, programmes int) {
	negatives := map[string]bool{}
	for id := range b.forced[src] {
		ps, ok := e.progs[id]
		if !ok {
			continue
		}
		i := b.match(src, id, nil, negatives)
		if i < 0 {
			continue
		}
		channels++
		for _, p := range ps {
			if p.stop <= b.from || p.start >= b.to || b.total >= maxProgrammes {
				continue
			}
			b.out[i] = append(b.out[i], p)
			b.total++
			programmes++
		}
	}
	return channels, programmes
}

var (
	progOpen  = []byte("<programme")
	progClose = []byte("</programme>")
)

const scanChunk = 256 << 10

// splitProgrammes is a bufio.SplitFunc yielding text that ends with
// "</programme>". Text with no programme in it (the channel list, the
// header) is dropped in chunks so the buffer stays small.
func splitProgrammes(data []byte, atEOF bool) (int, []byte, error) {
	if i := bytes.Index(data, progClose); i >= 0 {
		end := i + len(progClose)
		return end, data[:end], nil
	}
	if atEOF {
		return len(data), nil, nil
	}
	if len(data) >= scanChunk {
		// Keep a programme that has started but not ended yet.
		if j := bytes.LastIndex(data, progOpen); j > 0 {
			return j, nil, nil
		} else if j < 0 {
			return len(data) - len(progClose), nil, nil
		}
		// A single programme bigger than the buffer: let the scanner grow it
		// (it fails with ErrTooLong past the limit, ending the scan).
	}
	return 0, nil, nil
}

// scanPinnedProgrammes returns the programmes of the channels in want
// (lower-case ids) that end after keepFrom. Only those elements are decoded
// as XML; everything else is skipped with a byte search.
func scanPinnedProgrammes(r io.Reader, want map[string]bool, keepFrom int64) (map[string][]epgProg, error) {
	out := map[string][]epgProg{}
	sc := bufio.NewScanner(r)
	sc.Buffer(make([]byte, 0, scanChunk*2), 4<<20)
	sc.Split(splitProgrammes)
	n := 0
	for sc.Scan() {
		tok := sc.Bytes()
		j := bytes.LastIndex(tok, progOpen)
		if j < 0 {
			continue
		}
		el := tok[j:]
		if len(el) <= len(progOpen) || !isXMLSpace(el[len(progOpen)]) {
			continue
		}
		tagEnd := bytes.IndexByte(el, '>')
		if tagEnd < 0 {
			continue
		}
		id := strings.ToLower(xmlAttr(el[:tagEnd], "channel"))
		if !want[id] {
			continue
		}
		var p xmlProgramme
		if newXMLTVDecoder(bytes.NewReader(el)).Decode(&p) != nil {
			continue
		}
		start, ok1 := parseXMLTVTime(p.Start)
		stop, ok2 := parseXMLTVTime(p.Stop)
		if !ok2 && ok1 {
			stop, ok2 = start+1800, true
		}
		if !ok1 || !ok2 || stop <= keepFrom {
			continue
		}
		ep := epgProg{start: start, stop: stop}
		if len(p.Title) > 0 {
			ep.title = strings.TrimSpace(p.Title[0].Text)
		}
		if len(p.Desc) > 0 {
			ep.desc = truncRunes(strings.TrimSpace(p.Desc[0].Text), maxDescRunes)
		}
		out[id] = append(out[id], ep)
		if n++; n >= maxProgrammes {
			break
		}
	}
	if err := sc.Err(); err != nil && n == 0 {
		return nil, err
	} // a truncated download keeps what it got
	return out, nil
}

func isXMLSpace(c byte) bool { return c == ' ' || c == '\t' || c == '\n' || c == '\r' }

// xmlAttr returns the unescaped value of attribute name in a start tag.
func xmlAttr(tag []byte, name string) string {
	key := []byte(name)
	for i := 0; ; {
		k := bytes.Index(tag[i:], key)
		if k < 0 {
			return ""
		}
		k += i
		i = k + len(key)
		if k == 0 || !isXMLSpace(tag[k-1]) {
			continue
		}
		rest := bytes.TrimLeft(tag[i:], " \t\r\n")
		if len(rest) < 2 || rest[0] != '=' {
			continue
		}
		rest = bytes.TrimLeft(rest[1:], " \t\r\n")
		if len(rest) < 2 || (rest[0] != '"' && rest[0] != '\'') {
			continue
		}
		q := rest[0]
		end := bytes.IndexByte(rest[1:], q)
		if end < 0 {
			return ""
		}
		v := string(rest[1 : 1+end])
		if strings.IndexByte(v, '&') >= 0 {
			v = html.UnescapeString(v)
		}
		return strings.TrimSpace(v)
	}
}
