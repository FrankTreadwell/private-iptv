package vpn

// XMLTV (EPG) loader. Downloads every guide source through the WireGuard
// tunnel, transparently gunzips, stream-parses (constant memory regardless of
// file size), keeps only channels present in the playlist and programmes in
// the requested time window, and returns compact JSON.

import (
	"bufio"
	"bytes"
	"compress/gzip"
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"io"
	"net/http"
	"regexp"
	"sort"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

type EpgChannelRef struct {
	Key  string `json:"k"`  // caller's key for this playlist channel
	ID   string `json:"id"` // tvg-id (may be empty)
	Name string `json:"n"`  // display name
}

// EpgMap pins a playlist channel to a specific XMLTV channel in one source
// (chosen by the user, e.g. for a favorite with no automatic match).
type EpgMap struct {
	Key string `json:"k"`   // caller's channel key
	URL string `json:"url"` // guide source the channel id belongs to
	ID  string `json:"id"`  // XMLTV channel id in that source
}

type EpgRequest struct {
	URLs        []string        `json:"urls"`
	Channels    []EpgChannelRef `json:"channels"`
	PastHours   int             `json:"pastHours"`
	FutureHours int             `json:"futureHours"`
	Maps        []EpgMap        `json:"maps"`
	// MapOnly sources are used only for Maps: no automatic matching, so a big
	// public guide added for a few favorites does not attach to anything else.
	MapOnly []string `json:"mapOnly"`
}

type epgProg struct {
	start, stop int64
	title, desc string
	cats        string // "|"-joined <category> values, only for sports programmes
	live        bool   // <live/>
}

// sportWords mark a sports <category> ("Sports", "Sports event", "Basketball"…).
var sportWords = []string{
	"sport", "football", "soccer", "basketball", "baseball", "hockey", "tennis", "golf", "boxing", "mma",
	"wrestling", "racing", "motor", "cricket", "rugby", "olympic", "athletics", "cycling", "volleyball", "darts", "snooker",
}

// sportsCategories returns the categories joined by "|" if any of them is a
// sports one, else "" (keeps the guide JSON small).
func sportsCategories(cats []xmlText) string {
	sporty := false
	vals := make([]string, 0, len(cats))
	for _, c := range cats {
		v := strings.TrimSpace(c.Text)
		if v == "" {
			continue
		}
		vals = append(vals, v)
		lv := strings.ToLower(v)
		for _, w := range sportWords {
			if strings.Contains(lv, w) {
				sporty = true
				break
			}
		}
	}
	if !sporty {
		return ""
	}
	return truncRunes(strings.Join(vals, "|"), 120)
}

type EpgSourceResult struct {
	URL        string `json:"url"`
	OK         bool   `json:"ok"`
	Error      string `json:"error,omitempty"`
	Channels   int    `json:"channels"`
	Programmes int    `json:"programmes"`
}

const (
	maxDescRunes  = 400
	maxProgrammes = 3_000_000
)

type epgBuilder struct {
	byID    map[string][]string            // lower tvg-id -> keys
	byName  map[string][]string            // normalized name -> keys
	idx     map[string]int                 // xmltv channel id -> output index
	keyMap  map[string]int                 // caller key -> output index
	keyByID map[string]bool                // key was matched by id (beats name matches)
	byCall  map[string][]string            // US call sign (WNET) -> keys
	forced  map[string]map[string][]string // source URL -> lower xmltv id -> keys
	keyForc map[string]bool                // key pinned by a user mapping (beats all)
	fDone   map[string]bool                // source+id whose forced keys are assigned
	mapOnly map[string]bool
	out     [][]epgProg
	from    int64
	to      int64
	total   int
}

func newEpgBuilder(req EpgRequest) *epgBuilder {
	b := &epgBuilder{
		byID: map[string][]string{}, byName: map[string][]string{},
		idx: map[string]int{}, keyMap: map[string]int{}, keyByID: map[string]bool{},
		byCall: map[string][]string{}, forced: map[string]map[string][]string{},
		keyForc: map[string]bool{}, fDone: map[string]bool{}, mapOnly: map[string]bool{},
	}
	for _, m := range req.Maps {
		u, id := strings.TrimSpace(m.URL), strings.ToLower(strings.TrimSpace(m.ID))
		if u == "" || id == "" || m.Key == "" {
			continue
		}
		if b.forced[u] == nil {
			b.forced[u] = map[string][]string{}
		}
		b.forced[u][id] = append(b.forced[u][id], m.Key)
	}
	for _, u := range req.MapOnly {
		b.mapOnly[strings.TrimSpace(u)] = true
	}
	for _, c := range req.Channels {
		for _, cs := range callSigns(c.Name) {
			b.byCall[cs] = append(b.byCall[cs], c.Key)
		}
		if c.ID != "" {
			id := strings.ToLower(strings.TrimSpace(c.ID))
			b.byID[id] = append(b.byID[id], c.Key)
		}
		if n := NormalizeChannelName(c.Name); n != "" {
			b.byName[n] = append(b.byName[n], c.Key)
		}
	}
	past, future := req.PastHours, req.FutureHours
	if past <= 0 {
		past = 3
	}
	if future <= 0 {
		future = 36
	}
	now := time.Now().Unix()
	b.from, b.to = now-int64(past)*3600, now+int64(future)*3600
	return b
}

// match resolves an XMLTV channel to an output slot. negatives caches misses
// per source (another source may list different display names).
// Priority: user mapping > tvg-id > normalized name > call sign.
func (b *epgBuilder) match(src, id string, names []string, negatives map[string]bool) int {
	forced := b.forced[src][strings.ToLower(id)]
	if i, ok := b.idx[id]; ok {
		b.assignForced(src, id, forced, i)
		return i
	}
	if negatives[id] {
		return -1
	}
	var idKeys, nameKeys, callKeys []string
	if !b.mapOnly[src] {
		idKeys = b.byID[strings.ToLower(id)]
		for _, n := range names {
			nameKeys = append(nameKeys, b.byName[NormalizeChannelName(n)]...)
		}
		if len(idKeys) == 0 && len(nameKeys) == 0 {
			for _, n := range names {
				for _, cs := range callSigns(n) {
					callKeys = append(callKeys, b.byCall[cs]...)
				}
			}
		}
	}
	if len(idKeys) == 0 && len(nameKeys) == 0 && len(callKeys) == 0 && len(forced) == 0 {
		negatives[id] = true
		return -1
	}
	i := len(b.out)
	b.out = append(b.out, nil)
	b.idx[id] = i
	for _, k := range idKeys {
		if !b.keyForc[k] {
			b.keyMap[k] = i
			b.keyByID[k] = true
		}
	}
	for _, ks := range [][]string{nameKeys, callKeys} {
		for _, k := range ks {
			if _, taken := b.keyMap[k]; !taken {
				b.keyMap[k] = i
			}
		}
	}
	b.assignForced(src, id, forced, i)
	return i
}

func (b *epgBuilder) assignForced(src, id string, keys []string, i int) {
	if len(keys) == 0 {
		return
	}
	done := src + "\x00" + id
	if b.fDone[done] {
		return
	}
	b.fDone[done] = true
	for _, k := range keys {
		b.keyMap[k] = i
		b.keyForc[k] = true
	}
}

// callSignStop lists all-caps words that look like US call signs (W/K + 3
// letters) but commonly appear in channel names.
var callSignStop = map[string]bool{
	"KIDS": true, "KING": true, "KISS": true, "KICK": true, "KIND": true, "KEEP": true, "KILL": true, "KNOW": true,
	"WILD": true, "WEST": true, "WIFE": true, "WORK": true, "WEEK": true, "WILL": true, "WAVE": true, "WIND": true,
	"WINE": true, "WISE": true, "WOOD": true, "WORD": true, "WALL": true, "WALK": true, "WARS": true, "WASH": true,
	"WAYS": true, "WHAT": true, "WHEN": true, "WITH": true, "WIRE": true, "WOLF": true, "WEAR": true, "WISH": true,
	"WAIT": true, "WAKE": true, "WARM": true, "WELL": true, "WHIP": true, "WIDE": true, "WING": true, "WINS": true,
	"KART": true, "KEYS": true, "KNOT": true,
}

// callSignRe matches US call signs in capitals, with an optional digital
// suffix glued on or hyphenated: WNET, WNET-DT, WNETDT, KTLA-TV, WXYZ-LD2.
var callSignRe = regexp.MustCompile(`\b([WK][A-Z]{3})(?:-?(?:DT|TV|LD|CD|CA)\d*)?\b`)

// callSigns extracts US broadcast call signs (WNET, KTLA) written in capitals.
func callSigns(s string) []string {
	var out []string
	for _, m := range callSignRe.FindAllStringSubmatch(s, -1) {
		if !callSignStop[m[1]] {
			out = append(out, m[1])
		}
	}
	return out
}

type xmlText struct {
	Text string `xml:",chardata"`
}

type xmlChannel struct {
	ID    string    `xml:"id,attr"`
	Names []xmlText `xml:"display-name"`
}

type xmlProgramme struct {
	Start   string    `xml:"start,attr"`
	Stop    string    `xml:"stop,attr"`
	Channel string    `xml:"channel,attr"`
	Title    []xmlText `xml:"title"`
	Desc     []xmlText `xml:"desc"`
	Category []xmlText `xml:"category"`
	Live     *struct{} `xml:"live"`
}

func newXMLTVDecoder(r io.Reader) *xml.Decoder {
	d := xml.NewDecoder(r)
	d.Strict = false
	d.AutoClose = xml.HTMLAutoClose
	d.Entity = xml.HTMLEntity
	d.CharsetReader = charsetReader
	return d
}

func (b *epgBuilder) parse(r io.Reader, src string) (channels, programmes int, err error) {
	d := newXMLTVDecoder(r)
	negatives := map[string]bool{}
	for {
		tok, err := d.Token()
		if err == io.EOF {
			return channels, programmes, nil
		}
		if err != nil {
			if programmes > 0 { // truncated file: keep what we got
				return channels, programmes, nil
			}
			return channels, programmes, err
		}
		se, ok := tok.(xml.StartElement)
		if !ok {
			continue
		}
		switch se.Name.Local {
		case "channel":
			var c xmlChannel
			if d.DecodeElement(&c, &se) != nil {
				continue
			}
			names := make([]string, 0, len(c.Names))
			for _, n := range c.Names {
				names = append(names, n.Text)
			}
			if b.match(src, c.ID, names, negatives) >= 0 {
				channels++
			}
		case "programme":
			// Cheap pre-filter on attributes before decoding the element body.
			var chID, startS, stopS string
			for _, a := range se.Attr {
				switch a.Name.Local {
				case "channel":
					chID = a.Value
				case "start":
					startS = a.Value
				case "stop":
					stopS = a.Value
				}
			}
			i := b.match(src, chID, nil, negatives)
			start, ok1 := parseXMLTVTime(startS)
			stop, ok2 := parseXMLTVTime(stopS)
			if !ok2 && ok1 {
				stop, ok2 = start+1800, true
			}
			if i < 0 || !ok1 || !ok2 || stop <= b.from || start >= b.to || b.total >= maxProgrammes {
				d.Skip()
				continue
			}
			var p xmlProgramme
			if d.DecodeElement(&p, &se) != nil {
				continue
			}
			ep := epgProg{start: start, stop: stop}
			if len(p.Title) > 0 {
				ep.title = strings.TrimSpace(p.Title[0].Text)
			}
			if len(p.Desc) > 0 {
				ep.desc = truncRunes(strings.TrimSpace(p.Desc[0].Text), maxDescRunes)
			}
			ep.cats = sportsCategories(p.Category)
			ep.live = p.Live != nil
			b.out[i] = append(b.out[i], ep)
			b.total++
			programmes++
		}
	}
}

func (b *epgBuilder) finish() {
	for i, ps := range b.out {
		sort.Slice(ps, func(a, c int) bool { return ps[a].start < ps[c].start })
		w := 0
		for j := range ps { // dedupe identical start times (overlapping sources)
			if w > 0 && ps[w-1].start == ps[j].start {
				continue
			}
			ps[w] = ps[j]
			w++
		}
		b.out[i] = ps[:w]
	}
}

func (b *epgBuilder) json(sources []EpgSourceResult) string {
	chans := make([][][]any, len(b.out))
	n := 0
	for i, ps := range b.out {
		rows := make([][]any, len(ps))
		for j, p := range ps {
			// Optional 5th/6th fields (sports categories, live flag) only when
			// set; older apps read just the first four.
			switch {
			case p.live:
				rows[j] = []any{p.start, p.stop, p.title, p.desc, p.cats, 1}
			case p.cats != "":
				rows[j] = []any{p.start, p.stop, p.title, p.desc, p.cats}
			default:
				rows[j] = []any{p.start, p.stop, p.title, p.desc}
			}
		}
		chans[i] = rows
		n += len(ps)
	}
	buf, _ := json.Marshal(map[string]any{
		"channels": chans, "map": b.keyMap, "programmes": n, "sources": sources,
	})
	return string(buf)
}

// LoadEPG fetches and merges all sources through the tunnel.
func LoadEPG(ctx context.Context, req EpgRequest) (string, error) {
	t := Default.activeTunnel()
	if t == nil {
		return "", errors.New("VPN is not connected; guide download blocked")
	}
	b := newEpgBuilder(req)
	var results []EpgSourceResult
	for _, u := range req.URLs {
		u = strings.TrimSpace(u)
		if u == "" {
			continue
		}
		res := EpgSourceResult{URL: u}
		var ch, pr int
		var err error
		if b.mapOnly[u] {
			ch, pr, err = loadPinnedSource(ctx, t, u, b) // fast scan + cache (epg_pinned.go)
		} else {
			ch, pr, err = fetchAndParse(ctx, t, u, b)
		}
		res.Channels, res.Programmes = ch, pr
		if err != nil {
			res.Error = err.Error()
		} else {
			res.OK = true
		}
		results = append(results, res)
	}
	b.finish()
	return b.json(results), nil
}

func fetchAndParse(ctx context.Context, t *tunnel, u string, b *epgBuilder) (int, int, error) {
	ctx, cancel := context.WithTimeout(ctx, 4*time.Minute)
	defer cancel()
	r, closeFn, err := openGuide(ctx, t, u)
	if err != nil {
		return 0, 0, err
	}
	defer closeFn()
	return b.parse(r, u)
}

// openGuide downloads a guide through the tunnel (kill switch attached) and
// returns a reader over the XML, gunzipping when needed.
func openGuide(ctx context.Context, t *tunnel, u string) (io.Reader, func(), error) {
	if !strings.HasPrefix(u, "http://") && !strings.HasPrefix(u, "https://") {
		return nil, nil, errors.New("only http(s) guide URLs can be fetched through the VPN")
	}
	ctx, cancel := context.WithCancel(ctx)
	stop := context.AfterFunc(t.ctx, cancel) // kill switch
	release := func() {
		stop()
		cancel()
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
	if err != nil {
		release()
		return nil, nil, err
	}
	req.Header.Set("User-Agent", defaultUA)
	resp, err := t.client.Do(req)
	if err != nil {
		release()
		return nil, nil, fmt.Errorf("download via VPN: %w", err)
	}
	if resp.StatusCode != http.StatusOK {
		resp.Body.Close()
		release()
		return nil, nil, fmt.Errorf("HTTP %d", resp.StatusCode)
	}
	closeFn := func() {
		resp.Body.Close()
		release()
	}
	br := bufio.NewReaderSize(resp.Body, 256<<10)
	if magic, _ := br.Peek(2); len(magic) == 2 && magic[0] == 0x1f && magic[1] == 0x8b {
		gz, err := gzip.NewReader(br)
		if err != nil {
			closeFn()
			return nil, nil, fmt.Errorf("gunzip: %w", err)
		}
		return bufio.NewReaderSize(gz, 256<<10), func() { gz.Close(); closeFn() }, nil
	}
	return br, closeFn, nil
}

// GuideChannel is one <channel> of a guide, for the "find guide" picker.
type GuideChannel struct {
	ID    string   `json:"id"`
	Names []string `json:"names"`
}

const maxListedChannels = 100_000

// ListGuideChannels returns the channels a guide offers. XMLTV lists all
// <channel> elements before the programmes, so it stops at the first
// <programme> and does not download the rest of a large file.
func ListGuideChannels(ctx context.Context, u string) ([]GuideChannel, error) {
	t := Default.activeTunnel()
	if t == nil {
		return nil, errors.New("VPN is not connected; guide download blocked")
	}
	ctx, cancel := context.WithTimeout(ctx, 3*time.Minute)
	defer cancel()
	r, closeFn, err := openGuide(ctx, t, strings.TrimSpace(u))
	if err != nil {
		return nil, err
	}
	defer closeFn()
	return listChannels(r)
}

func listChannels(r io.Reader) ([]GuideChannel, error) {
	d := newXMLTVDecoder(r)
	out := []GuideChannel{}
	for len(out) < maxListedChannels {
		tok, err := d.Token()
		if err != nil {
			if err == io.EOF || len(out) > 0 {
				return out, nil
			}
			return nil, err
		}
		se, ok := tok.(xml.StartElement)
		if !ok {
			continue
		}
		switch se.Name.Local {
		case "channel":
			var c xmlChannel
			if d.DecodeElement(&c, &se) != nil || c.ID == "" {
				continue
			}
			gc := GuideChannel{ID: c.ID}
			for _, n := range c.Names {
				if t := strings.TrimSpace(n.Text); t != "" {
					gc.Names = append(gc.Names, t)
				}
			}
			out = append(out, gc)
		case "programme":
			if len(out) > 0 {
				return out, nil
			}
			d.Skip()
		}
	}
	return out, nil
}

// GuideChannelsJSON is the JSON facade for ListGuideChannels.
func GuideChannelsJSON(u string) string {
	cs, err := ListGuideChannels(context.Background(), u)
	if err != nil {
		return errJSON(err)
	}
	buf, _ := json.Marshal(map[string]any{"channels": cs})
	return string(buf)
}

// parseXMLTVTime parses "YYYYMMDDhhmmss[ +hhmm]" (seconds optional).
func parseXMLTVTime(s string) (int64, bool) {
	s = strings.TrimSpace(s)
	n := 0
	for n < len(s) && n < 14 && s[n] >= '0' && s[n] <= '9' {
		n++
	}
	var layout string
	switch n {
	case 14:
		layout = "20060102150405"
	case 12:
		layout = "200601021504"
	default:
		return 0, false
	}
	loc := time.UTC
	if rest := strings.TrimSpace(s[n:]); len(rest) >= 5 && (rest[0] == '+' || rest[0] == '-') {
		var hh, mm int
		if _, err := fmt.Sscanf(rest[1:5], "%02d%02d", &hh, &mm); err == nil {
			off := hh*3600 + mm*60
			if rest[0] == '-' {
				off = -off
			}
			loc = time.FixedZone("", off)
		}
	}
	tm, err := time.ParseInLocation(layout, s[:n], loc)
	if err != nil {
		return 0, false
	}
	return tm.Unix(), true
}

// NormalizeChannelName maps "UK: BBC One HD" and "BBC One" to the same key.
// The Dart side never needs to replicate this; matching happens here.
func NormalizeChannelName(s string) string {
	s = strings.TrimSpace(s)
	// Strip a short country/category prefix such as "UK:", "US |", "PRIME:", "AT&T:".
	if i := strings.IndexAny(s, ":|"); i > 0 && i <= 8 && i < len(s)-1 {
		s = s[i+1:]
	}
	var sb strings.Builder
	for _, r := range strings.ToLower(s) {
		// Modifier letters (unicode.Lm) are tags such as superscript "ᴿᴬᵂ".
		if (unicode.IsLetter(r) && !unicode.Is(unicode.Lm, r)) || unicode.IsDigit(r) {
			sb.WriteRune(r)
		}
	}
	out := sb.String()
	for changed := true; changed; {
		changed = false
		for _, suf := range []string{"fhd", "uhd", "hevc", "hd", "sd", "4k", "hq"} {
			if len(out) > len(suf)+1 && strings.HasSuffix(out, suf) {
				out = out[:len(out)-len(suf)]
				changed = true
			}
		}
	}
	return out
}

func truncRunes(s string, n int) string {
	if utf8.RuneCountInString(s) <= n {
		return s
	}
	r := []rune(s)
	return string(r[:n]) + "…"
}

// charsetReader handles the non-UTF-8 encodings XMLTV files commonly declare.
func charsetReader(label string, in io.Reader) (io.Reader, error) {
	switch strings.ToLower(strings.TrimSpace(label)) {
	case "iso-8859-1", "iso8859-1", "latin1", "latin-1", "windows-1252", "cp1252", "iso-8859-15":
		return &latin1Reader{r: bufio.NewReaderSize(in, 64<<10)}, nil
	default: // utf-8, us-ascii, unknown: pass through
		return in, nil
	}
}

type latin1Reader struct {
	r   *bufio.Reader
	buf bytes.Buffer
}

func (l *latin1Reader) Read(p []byte) (int, error) {
	for l.buf.Len() < len(p) {
		c, err := l.r.ReadByte()
		if err != nil {
			if l.buf.Len() > 0 {
				break
			}
			return 0, err
		}
		if c < 0x80 {
			l.buf.WriteByte(c)
		} else {
			l.buf.WriteRune(rune(c))
		}
	}
	return l.buf.Read(p)
}

// EpgJSON is the JSON facade used by the C export.
func EpgJSON(reqJSON string) string {
	var req EpgRequest
	if err := json.Unmarshal([]byte(reqJSON), &req); err != nil {
		return errJSON(err)
	}
	out, err := LoadEPG(context.Background(), req)
	if err != nil {
		return errJSON(err)
	}
	return out
}
