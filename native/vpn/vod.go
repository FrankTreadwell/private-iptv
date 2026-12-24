package vpn

// On-demand catalog (movies or series) of an Xtream provider.
//
// These lists run to 50,000+ titles and tens of MB of JSON, so they are read
// as a stream, one entry at a time, and only what the poster grids and the
// search need is kept. Everything is fetched through the tunnel.

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"strconv"
	"strings"
	"time"
)

type vodRequest struct {
	CategoriesURL string `json:"categories_url"`
	ItemsURL      string `json:"items_url"`
	IDKey         string `json:"id_key"` // "stream_id" (movies) or "series_id"
}

type vodCatalog struct {
	Categories [][2]string `json:"categories"` // id, name
	// Entries are arrays to keep the result small:
	// id, name, category indexes, poster, year, rating, added (unix), extension,
	// TMDB number (0 = unknown), genre text (series only),
	// release date as 20190531 (0 = unknown)
	Items [][11]any `json:"items"`
}

const (
	maxVodBytes = 512 << 20
	maxVodItems = 500_000
)

// flexStr accepts what panels send for the same field: a string, a number,
// null, or something else entirely (ignored).
type flexStr string

func (f *flexStr) UnmarshalJSON(b []byte) error {
	*f = ""
	switch {
	case len(b) == 0 || b[0] == 'n' || b[0] == '{' || b[0] == '[':
	case b[0] == '"':
		var s string
		if err := json.Unmarshal(b, &s); err != nil {
			return err
		}
		*f = flexStr(strings.TrimSpace(s))
	default:
		*f = flexStr(b)
	}
	return nil
}

// flexList accepts a list of strings/numbers; anything else is empty.
type flexList []flexStr

func (l *flexList) UnmarshalJSON(b []byte) error {
	*l = nil
	if len(b) == 0 || b[0] != '[' {
		return nil
	}
	return json.Unmarshal(b, (*[]flexStr)(l))
}

type vodEntry struct {
	StreamID     flexStr  `json:"stream_id"`
	SeriesID     flexStr  `json:"series_id"`
	Name         flexStr  `json:"name"`
	Title        flexStr  `json:"title"`
	CategoryID   flexStr  `json:"category_id"`
	CategoryIDs  flexList `json:"category_ids"`
	Icon         flexStr  `json:"stream_icon"`
	Cover        flexStr  `json:"cover"`
	Year         flexStr  `json:"year"`
	ReleaseDate  flexStr  `json:"releaseDate"`
	ReleaseDate2 flexStr  `json:"release_date"`
	Rating       flexStr  `json:"rating"`
	Added        flexStr  `json:"added"`
	LastModified flexStr  `json:"last_modified"`
	Ext          flexStr  `json:"container_extension"`
	Tmdb         flexStr  `json:"tmdb"`
	TmdbID       flexStr  `json:"tmdb_id"`
	Genre        flexStr  `json:"genre"`
}

type vodCategory struct {
	ID   flexStr `json:"category_id"`
	Name flexStr `json:"category_name"`
}

func firstOf(vs ...flexStr) string {
	for _, v := range vs {
		if v != "" {
			return string(v)
		}
	}
	return ""
}

// eachJSON calls fn for every element of a JSON list, or every value of a JSON
// object (some panels key their lists by number), without loading it whole.
func eachJSON(r io.Reader, fn func(d *json.Decoder) error) error {
	d := json.NewDecoder(r)
	tok, err := d.Token()
	if err != nil {
		return errors.New("the provider's answer is not valid JSON")
	}
	open, ok := tok.(json.Delim)
	if !ok || (open != '[' && open != '{') {
		return errors.New("unexpected answer from provider")
	}
	for d.More() {
		if open == '{' {
			if _, err := d.Token(); err != nil {
				return err
			}
		}
		if err := fn(d); err != nil {
			return err
		}
	}
	_, err = d.Token() // the closing bracket; missing if the download was cut short
	return err
}

// decodeInto decodes one element, skipping elements of the wrong type. Other
// errors (broken JSON, a dropped connection) end the list.
func decodeInto(d *json.Decoder, v any) (ok bool, err error) {
	err = d.Decode(v)
	var te *json.UnmarshalTypeError
	if errors.As(err, &te) {
		return false, nil
	}
	return err == nil, err
}

func parseVodCategories(r io.Reader) ([][2]string, error) {
	out := [][2]string{}
	err := eachJSON(r, func(d *json.Decoder) error {
		var c vodCategory
		ok, err := decodeInto(d, &c)
		if ok && c.ID != "" {
			out = append(out, [2]string{string(c.ID), string(c.Name)})
		}
		return err
	})
	return out, err
}

func parseVodItems(r io.Reader, idKey string, cats [][2]string) ([][11]any, error) {
	index := make(map[string]int, len(cats))
	for i, c := range cats {
		index[c[0]] = i
	}
	out := [][11]any{}
	seen := 0
	err := eachJSON(r, func(d *json.Decoder) error {
		var e vodEntry
		ok, err := decodeInto(d, &e)
		seen++
		if err != nil {
			return err
		}
		id := string(e.StreamID)
		if idKey == "series_id" {
			id = string(e.SeriesID)
		}
		if !ok || id == "" {
			return nil
		}
		if len(out) >= maxVodItems {
			return fmt.Errorf("the provider lists more than %d titles", maxVodItems)
		}
		name := firstOf(e.Name, e.Title)
		if name == "" {
			name = "Untitled " + id
		}
		in := []int{}
		for _, c := range append(flexList{e.CategoryID}, e.CategoryIDs...) {
			if i, ok := index[string(c)]; ok && !containsInt(in, i) {
				in = append(in, i)
			}
		}
		out = append(out, [11]any{
			id, name, in,
			firstOf(e.Icon, e.Cover),
			vodYear(string(e.Year), firstOf(e.ReleaseDate, e.ReleaseDate2), name),
			vodRating(string(e.Rating)),
			vodTime(firstOf(e.Added, e.LastModified)),
			strings.TrimPrefix(string(e.Ext), "."),
			vodTime(firstOf(e.Tmdb, e.TmdbID)), // same rules: a positive whole number
			string(e.Genre),
			vodDate(firstOf(e.ReleaseDate, e.ReleaseDate2)),
		})
		return nil
	})
	if err != nil {
		return nil, err
	}
	if len(out) == 0 && seen > 0 {
		return nil, errors.New("unexpected answer from provider")
	}
	return out, nil
}

func containsInt(s []int, v int) bool {
	for _, x := range s {
		if x == v {
			return true
		}
	}
	return false
}

// vodYear finds the year in the year field, the release date, or a "(2019)"
// at the end of the name. 0 = unknown.
func vodYear(year, date, name string) int {
	ok := func(s string) int {
		if len(s) < 4 {
			return 0
		}
		y, err := strconv.Atoi(s[:4])
		if err != nil || y < 1880 || y > 2100 {
			return 0
		}
		return y
	}
	if y := ok(year); y != 0 {
		return y
	}
	if y := ok(date); y != 0 {
		return y
	}
	n := strings.TrimSpace(name)
	if l := len(n); l >= 6 && n[l-1] == ')' && n[l-6] == '(' {
		return ok(n[l-5 : l-1])
	}
	return 0
}

// vodDate turns "2019-05-31" (or longer) into 20190531. 0 = no full date.
func vodDate(s string) int {
	if len(s) < 10 {
		return 0
	}
	t, err := time.Parse("2006-01-02", s[:10])
	if err != nil || t.Year() < 1880 || t.Year() > 2100 {
		return 0
	}
	return t.Year()*10000 + int(t.Month())*100 + t.Day()
}

func vodRating(s string) float64 {
	f, err := strconv.ParseFloat(s, 64)
	if err != nil || !(f > 0 && f <= 10) { // also drops NaN, which JSON can't hold
		return 0
	}
	return f
}

func vodTime(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < 0 {
		return 0
	}
	return n
}

// vodError drops the URL from download errors: it contains the IPTV password.
func vodError(err error) error {
	var ue *url.Error
	if errors.As(err, &ue) {
		return fmt.Errorf("download via VPN: %w", ue.Err)
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return errors.New("the download was cut short")
	}
	return err
}

func loadVod(ctx context.Context, t *tunnel, req vodRequest) (*vodCatalog, error) {
	get := func(u string, fn func(io.Reader) error) error {
		r, closeFn, err := openGuide(ctx, t, u)
		if err != nil {
			return err
		}
		defer closeFn()
		return fn(io.LimitReader(r, maxVodBytes))
	}
	cat := &vodCatalog{Categories: [][2]string{}}
	// Titles are still useful without categories, so a failure here isn't fatal.
	_ = get(req.CategoriesURL, func(r io.Reader) error {
		cs, err := parseVodCategories(r)
		if err == nil {
			cat.Categories = cs
		}
		return err
	})
	err := get(req.ItemsURL, func(r io.Reader) (err error) {
		cat.Items, err = parseVodItems(r, req.IDKey, cat.Categories)
		return err
	})
	if err != nil {
		return nil, vodError(err)
	}
	return cat, nil
}

// VodCatalogJSON downloads one catalog through the tunnel. Blocking.
func VodCatalogJSON(reqJSON string) string {
	var req vodRequest
	if err := json.Unmarshal([]byte(reqJSON), &req); err != nil {
		return errJSON(errors.New("bad catalog request"))
	}
	t := Default.activeTunnel()
	if t == nil {
		return errJSON(errors.New("VPN is not connected; download blocked"))
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	cat, err := loadVod(ctx, t, req)
	if err != nil {
		return errJSON(err)
	}
	b, err := json.Marshal(cat)
	if err != nil {
		return errJSON(err)
	}
	return string(b)
}
