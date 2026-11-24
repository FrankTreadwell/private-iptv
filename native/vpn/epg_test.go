package vpn

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

func TestNormalizeChannelName(t *testing.T) {
	same := [][2]string{
		{"UK: BBC One HD", "BBC One"},
		{"US | CNN FHD", "cnn"},
		{"Das Erste HD", "das erste"},
		{"Sky Sports 1 UHD", "sky sports 1"},
		{"PRIME: PBS NATURE ᴿᴬᵂ", "PBS Nature"},
		{"AT&T: BBC AMERICA ᴿᴬᵂ", "BBC America"},
	}
	for _, p := range same {
		if a, b := NormalizeChannelName(p[0]), NormalizeChannelName(p[1]); a != b {
			t.Errorf("%q -> %q, %q -> %q; want equal", p[0], a, p[1], b)
		}
	}
	if NormalizeChannelName("HD") == "" {
		t.Error("must not strip a name down to nothing")
	}
}

func TestParseXMLTVTime(t *testing.T) {
	got, ok := parseXMLTVTime("20261121120000 +0100")
	want := time.Date(2026, 11, 21, 11, 0, 0, 0, time.UTC).Unix()
	if !ok || got != want {
		t.Fatalf("got %d,%v want %d", got, ok, want)
	}
	if _, ok := parseXMLTVTime("202611211200"); !ok {
		t.Error("12-digit form should parse")
	}
	if _, ok := parseXMLTVTime("garbage"); ok {
		t.Error("garbage parsed")
	}
}

func TestEpgParseMatchAndFilter(t *testing.T) {
	now := time.Now().UTC()
	ts := func(d time.Duration) string { return now.Add(d).Format("20060102150405") + " +0000" }
	xmltv := fmt.Sprintf(`<?xml version="1.0" encoding="ISO-8859-1"?>
<tv>
 <channel id="bbc1.uk"><display-name>BBC One</display-name></channel>
 <channel id="cnn.us"><display-name>CNN International</display-name><display-name>CNN</display-name></channel>
 <channel id="unused"><display-name>Nobody Watches</display-name></channel>
 <programme start="%s" stop="%s" channel="bbc1.uk"><title>News</title><desc>Caf`+"\xe9"+` &amp; more</desc></programme>
 <programme start="%s" stop="%s" channel="bbc1.uk"><title>Old show</title></programme>
 <programme start="%s" stop="%s" channel="cnn.us"><title>World</title></programme>
 <programme start="%s" stop="%s" channel="cnn.us"><title>World dup</title></programme>
 <programme start="%s" stop="%s" channel="unused"><title>X</title></programme>
</tv>`,
		ts(-10*time.Minute), ts(50*time.Minute),
		ts(-48*time.Hour), ts(-47*time.Hour), // outside window
		ts(0), ts(time.Hour),
		ts(0), ts(time.Hour), // duplicate start
		ts(0), ts(time.Hour))

	b := newEpgBuilder(EpgRequest{Channels: []EpgChannelRef{
		{Key: "id:BBC1.UK", ID: "BBC1.UK", Name: "BBC 1"}, // id match, case-insensitive
		{Key: "n:US: CNN HD", Name: "US: CNN HD"},         // name match
		{Key: "n:Missing", Name: "Missing"},
	}})
	ch, pr, err := b.parse(strings.NewReader(xmltv), "src")
	if err != nil {
		t.Fatal(err)
	}
	b.finish()
	if ch != 2 || pr != 3 {
		t.Errorf("channels=%d programmes=%d, want 2 and 3", ch, pr)
	}
	var out struct {
		Channels [][][]any      `json:"channels"`
		Map      map[string]int `json:"map"`
	}
	if err := json.Unmarshal([]byte(b.json(nil)), &out); err != nil {
		t.Fatal(err)
	}
	bbc := out.Channels[out.Map["id:BBC1.UK"]]
	if len(bbc) != 1 || bbc[0][2] != "News" || bbc[0][3] != "Café & more" {
		t.Errorf("bbc = %v", bbc)
	}
	cnn, ok := out.Map["n:US: CNN HD"]
	if !ok || len(out.Channels[cnn]) != 1 {
		t.Errorf("cnn not matched or not deduped: %v", out)
	}
	if _, ok := out.Map["n:Missing"]; ok {
		t.Error("unmatched channel present")
	}
}

func TestEpgSportsCategoriesAndLive(t *testing.T) {
	now := time.Now().UTC()
	ts := func(d time.Duration) string { return now.Add(d).Format("20060102150405") + " +0000" }
	xmltv := fmt.Sprintf(`<tv>
 <channel id="espn.us"><display-name>ESPN</display-name></channel>
 <programme start="%s" stop="%s" channel="espn.us"><title>NBA Basketball</title><category>Sports event</category><category>Basketball</category><live/></programme>
 <programme start="%s" stop="%s" channel="espn.us"><title>Movie</title><category>Drama</category></programme>
</tv>`, ts(0), ts(time.Hour), ts(time.Hour), ts(2*time.Hour))
	b := newEpgBuilder(EpgRequest{Channels: []EpgChannelRef{{Key: "id:espn.us", ID: "espn.us", Name: "ESPN"}}})
	if _, _, err := b.parse(strings.NewReader(xmltv), "src"); err != nil {
		t.Fatal(err)
	}
	b.finish()
	var out struct {
		Channels [][][]any      `json:"channels"`
		Map      map[string]int `json:"map"`
	}
	if err := json.Unmarshal([]byte(b.json(nil)), &out); err != nil {
		t.Fatal(err)
	}
	rows := out.Channels[out.Map["id:espn.us"]]
	if len(rows) != 2 {
		t.Fatalf("rows = %v", rows)
	}
	if len(rows[0]) != 6 || rows[0][4] != "Sports event|Basketball" || rows[0][5] != float64(1) {
		t.Errorf("sports row = %v", rows[0])
	}
	if len(rows[1]) != 4 {
		t.Errorf("non-sports row should have 4 fields: %v", rows[1])
	}
}
