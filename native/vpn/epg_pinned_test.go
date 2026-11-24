package vpn

import (
	"compress/gzip"
	"os"
	"strings"
	"testing"
	"time"
)

func TestXMLAttr(t *testing.T) {
	cases := map[string]string{
		`<programme start="1" channel="CNN.us" stop="2"`: "CNN.us",
		`<programme xchannel="no" channel='A&amp;E.us'`:  "A&E.us",
		"<programme\n  channel = \"Spaced.us\"":          "Spaced.us",
		`<programme start="1"`:                           "",
	}
	for in, want := range cases {
		if got := xmlAttr([]byte(in), "channel"); got != want {
			t.Errorf("xmlAttr(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestPinnedScanAndBuilder(t *testing.T) {
	// Pad the channel list so the scanner has to drop chunks.
	pad := strings.Repeat(`<channel id="x"><display-name>filler</display-name></channel>`, 20000)
	xml := strings.Replace(guideXML(map[string]string{"Wanted.us": "Wanted", "Other.us": "Other", "A&amp;E.us": "A&E"}),
		"<tv>", "<tv>"+pad, 1)
	want := map[string]bool{"wanted.us": true, "a&e.us": true}
	progs, err := scanPinnedProgrammes(strings.NewReader(xml), want, time.Now().Add(-6*time.Hour).Unix())
	if err != nil {
		t.Fatal(err)
	}
	if len(progs) != 2 || len(progs["wanted.us"]) != 1 || progs["wanted.us"][0].title != "Wanted.us show" || len(progs["a&e.us"]) != 1 {
		t.Fatalf("progs = %+v", progs)
	}

	req := EpgRequest{
		Channels: []EpgChannelRef{{Key: "k1", Name: "Wanted"}, {Key: "k2", Name: "Other"}},
		Maps:     []EpgMap{{Key: "k1", URL: "big", ID: "Wanted.us"}},
		MapOnly:  []string{"big"},
	}
	b := newEpgBuilder(req)
	ch, pr := b.addPinned("big", &pinnedEntry{ids: want, progs: progs, fetched: time.Now()})
	if ch != 1 || pr != 1 {
		t.Fatalf("addPinned = %d, %d", ch, pr)
	}
	if _, ok := b.keyMap["k2"]; ok {
		t.Fatal("map-only source attached to an unpinned channel")
	}
	if i, ok := b.keyMap["k1"]; !ok || len(b.out[i]) != 1 {
		t.Fatalf("k1 not mapped: %v", b.keyMap)
	}
}

func TestPinnedCacheCovers(t *testing.T) {
	e := &pinnedEntry{ids: map[string]bool{"a": true, "b": true}, fetched: time.Now()}
	if !e.covers(map[string]bool{"a": true}, time.Now()) {
		t.Fatal("subset should be covered")
	}
	if e.covers(map[string]bool{"c": true}, time.Now()) {
		t.Fatal("new id must miss")
	}
	if e.covers(map[string]bool{"a": true}, time.Now().Add(pinnedTTL+time.Minute)) {
		t.Fatal("stale entry must miss")
	}
}

// PIA_EPG_SAMPLE=path/to/head.gz runs the scanner over a real (partial)
// epgshare01 download.
func TestPinnedScanRealSample(t *testing.T) {
	p := os.Getenv("PIA_EPG_SAMPLE")
	if p == "" {
		t.Skip("PIA_EPG_SAMPLE not set")
	}
	f, err := os.Open(p)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	gz, err := gzip.NewReader(f)
	if err != nil {
		t.Fatal(err)
	}
	start := time.Now()
	progs, err := scanPinnedProgrammes(gz, map[string]bool{"abu.dhabi.hd.ae": true, "mbc.1.ae": true}, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("%d / %d programmes in %v", len(progs["abu.dhabi.hd.ae"]), len(progs["mbc.1.ae"]), time.Since(start))
	if len(progs["abu.dhabi.hd.ae"]) == 0 {
		t.Fatal("no programmes found")
	}
}
