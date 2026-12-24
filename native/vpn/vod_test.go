package vpn

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

var testCats = [][2]string{{"1", "Action"}, {"2", "Kids"}}

func TestVodItemsToleratesPanelQuirks(t *testing.T) {
	in := `[
	 {"stream_id":10,"name":" Heat (1995) ","category_id":"1","category_ids":[1,2,99],"stream_icon":"http://i/h.jpg","rating":"8.3","added":"1700000000","container_extension":"mkv","tmdb":"949"},
	 {"stream_id":"11","name":null,"title":"Up","category_id":2,"rating":7,"year":"2009","added":1700000001,"container_extension":".mp4","tmdb":14160,"genre":"Family"},
	 {"stream_id":12,"name":"","rating":"N/A","added":"","category_ids":"x"},
	 "junk",
	 {"name":"no id"}
	]`
	got, err := parseVodItems(strings.NewReader(in), "stream_id", testCats)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := json.Marshal(got)
	want := `[["10","Heat (1995)",[0,1],"http://i/h.jpg",1995,8.3,1700000000,"mkv",949,"",0],` +
		`["11","Up",[1],"",2009,7,1700000001,"mp4",14160,"Family",0],` +
		`["12","Untitled 12",[],"",0,0,0,"",0,"",0]]`
	if string(b) != want {
		t.Fatalf("\n got %s\nwant %s", b, want)
	}
}

func TestVodSeriesKeyedByNumber(t *testing.T) {
	in := `{"0":{"series_id":5,"name":"Dark","cover":"http://i/d.jpg","releaseDate":"2017-12-01","last_modified":"1600000000","category_id":"1"}}`
	got, err := parseVodItems(strings.NewReader(in), "series_id", testCats)
	if err != nil || len(got) != 1 || got[0][0] != "5" || got[0][3] != "http://i/d.jpg" || got[0][4] != 2017 || got[0][10] != 20171201 {
		t.Fatalf("%v %v", got, err)
	}
}

func TestVodBadAnswersAreErrors(t *testing.T) {
	for name, in := range map[string]string{
		"html":         "<html>",
		"login object": `{"user_info":{"auth":0}}`,
		"cut short":    `[{"stream_id":1,"name":"a"},{"stream_id":2,"na`,
		"no end":       `[{"stream_id":1,"name":"a"}`,
		"scalar":       `false`,
	} {
		if got, err := parseVodItems(strings.NewReader(in), "stream_id", nil); err == nil {
			t.Errorf("%s: no error, got %v", name, got)
		}
	}
	if got, err := parseVodItems(strings.NewReader("[]"), "stream_id", nil); err != nil || len(got) != 0 {
		t.Errorf("an empty list is not an error: %v %v", got, err)
	}
}

func TestLoadVodAndHidePassword(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Query().Get("action") {
		case "cats":
			fmt.Fprint(w, `[{"category_id":"1","category_name":"Action"}]`)
		case "items":
			fmt.Fprint(w, `[{"stream_id":1,"name":"Heat","category_id":"1"}]`)
		}
	}))
	defer srv.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	tun := &tunnel{ctx: ctx, client: srv.Client()}
	req := vodRequest{CategoriesURL: srv.URL + "/?action=cats", ItemsURL: srv.URL + "/?action=items", IDKey: "stream_id"}
	cat, err := loadVod(ctx, tun, req)
	if err != nil || len(cat.Items) != 1 || len(cat.Categories) != 1 {
		t.Fatalf("%+v %v", cat, err)
	}

	srv.Close()
	req.ItemsURL += "&password=hunter2"
	if _, err := loadVod(ctx, tun, req); err == nil || strings.Contains(err.Error(), "hunter2") {
		t.Fatalf("want an error without the password, got %v", err)
	}
}

func TestVodCatalogFailsClosedWithoutTunnel(t *testing.T) {
	out := VodCatalogJSON(`{"items_url":"http://example.com/","id_key":"stream_id"}`)
	if !strings.Contains(out, "VPN is not connected") {
		t.Fatal(out)
	}
}

func BenchmarkVodItems(b *testing.B) {
	var sb strings.Builder
	sb.WriteByte('[')
	for i := 0; i < 60_000; i++ {
		if i > 0 {
			sb.WriteByte(',')
		}
		fmt.Fprintf(&sb, `{"num":%d,"name":"Some Movie Title %d (2019)","stream_type":"movie","stream_id":%d,"stream_icon":"https://image.tmdb.org/t/p/w600_and_h900_bestv2/abcdefghijklmnop.jpg","rating":"6.5","rating_5based":3.2,"added":"1700000000","category_id":"1","category_ids":[1],"container_extension":"mkv","custom_sid":"","direct_source":""}`, i, i, i)
	}
	sb.WriteByte(']')
	s := sb.String()
	b.SetBytes(int64(len(s)))
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		if _, err := parseVodItems(strings.NewReader(s), "stream_id", testCats); err != nil {
			b.Fatal(err)
		}
	}
}
