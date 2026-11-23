package vpn

import (
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestCallSigns(t *testing.T) {
	cases := map[string][]string{
		"TV: NEW YORK, NY WNJN PBS 50 A3 HD NEW YORK": {"WNJN"},
		"AT&T: FOX (WNYW) ᴿᴬᵂ":                        {"WNYW"},
		"WNET-DT (PBS) New York":                      {"WNET"},
		"WNETDT":                                      {"WNET"},
		"KTLA-TV / WXYZ-LD2":                          {"KTLA", "WXYZ"},
		"US: PBS KIDS":                                nil, // KIDS is a stop word
		"Wnet":                                        nil, // must be capitals
	}
	for in, want := range cases {
		if got := callSigns(in); !reflect.DeepEqual(got, want) {
			t.Errorf("callSigns(%q) = %v, want %v", in, got, want)
		}
	}
}

func guideXML(channels map[string]string) string {
	now := time.Now().UTC()
	ts := func(d time.Duration) string { return now.Add(d).Format("20060102150405") + " +0000" }
	var sb strings.Builder
	sb.WriteString(`<?xml version="1.0"?><tv>`)
	for id, name := range channels {
		sb.WriteString(`<channel id="` + id + `"><display-name>` + name + `</display-name></channel>`)
	}
	for id := range channels {
		sb.WriteString(`<programme channel="` + id + `" start="` + ts(-time.Hour) + `" stop="` + ts(time.Hour) + `"><title>` + id + ` show</title></programme>`)
	}
	sb.WriteString(`</tv>`)
	return sb.String()
}

func TestEpgCallSignAndMappings(t *testing.T) {
	req := EpgRequest{
		Channels: []EpgChannelRef{
			{Key: "wnjn", Name: "TV: NEW YORK, NY WNJN PBS 50 A3 HD NEW YORK"},
			{Key: "roadshow", Name: "PRIME: PBS ANTIQUES ROADSHOW ᴿᴬᵂ"},
			{Key: "cnn", ID: "cnn.us", Name: "US: CNN HD"},
		},
		Maps: []EpgMap{
			{Key: "roadshow", URL: "public", ID: "Antiques.Roadshow.us"},
			{Key: "cnn", URL: "public", ID: "other"}, // user mapping beats tvg-id
		},
		MapOnly: []string{"public"},
	}
	b := newEpgBuilder(req)
	if _, _, err := b.parse(strings.NewReader(guideXML(map[string]string{
		"WNJN.us": "WNJN-DT (PBS) Montclair", "cnn.us": "CNN",
	})), "provider"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := b.parse(strings.NewReader(guideXML(map[string]string{
		"antiques.roadshow.us": "Antiques Roadshow", "other": "Other", "random": "PBS ANTIQUES ROADSHOW",
	})), "public"); err != nil {
		t.Fatal(err)
	}
	title := func(key string) string {
		i, ok := b.keyMap[key]
		if !ok || len(b.out[i]) == 0 {
			return ""
		}
		return b.out[i][0].title
	}
	if got := title("wnjn"); got != "WNJN.us show" {
		t.Errorf("call sign match: got %q", got)
	}
	if got := title("roadshow"); got != "antiques.roadshow.us show" {
		t.Errorf("mapping (case-insensitive id): got %q", got)
	}
	if got := title("cnn"); got != "other show" {
		t.Errorf("mapping should beat tvg-id: got %q", got)
	}
	// MapOnly source must not auto-match: "random" has the exact normalized name.
	if _, ok := b.idx["random"]; ok {
		t.Error("map-only source auto-matched a channel")
	}
}

func TestListChannelsStopsAtProgrammes(t *testing.T) {
	x := guideXML(map[string]string{"a": "Alpha", "b": "Beta"}) + strings.Repeat("<junk", 3) // never reached
	cs, err := listChannels(strings.NewReader(x))
	if err != nil || len(cs) != 2 {
		t.Fatalf("got %v, %v", cs, err)
	}
}
