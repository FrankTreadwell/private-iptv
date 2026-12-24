package syncsvc

// What the PC looked up at TMDB (genres, dates, ratings) for phones and TVs.
// Each device keeps its own copy and says which version it has, so the PC
// sends only the titles that changed since. The document comes from
// TmdbGenres (tmdb.dart):
//
//	{"v":2,"base":"<id of this collection>","ver":<version>,
//	 "movies":{"949":[..., rev]}}
//
// rev, always last, is the version in which a title was last looked up.

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strconv"
)

type genreEntry struct {
	id  string
	raw json.RawMessage
	rev int64
}

type genreStore struct {
	base    string
	ver     int64
	entries []genreEntry
}

func parseGenres(doc []byte) (*genreStore, error) {
	var d struct {
		Base   string                     `json:"base"`
		Ver    int64                      `json:"ver"`
		Movies map[string]json.RawMessage `json:"movies"`
	}
	if err := json.Unmarshal(doc, &d); err != nil {
		return nil, err
	}
	if d.Base == "" || d.Ver <= 0 {
		return nil, errors.New("genres without a version")
	}
	g := &genreStore{base: d.Base, ver: d.Ver, entries: make([]genreEntry, 0, len(d.Movies))}
	for id, raw := range d.Movies {
		i := bytes.LastIndexByte(raw, ',')
		if i < 0 {
			return nil, errors.New("bad genres entry")
		}
		rev, err := strconv.ParseInt(string(bytes.Trim(raw[i+1:], " ]")), 10, 64)
		if err != nil {
			return nil, errors.New("bad genres entry")
		}
		g.entries = append(g.entries, genreEntry{id, raw, rev})
	}
	return g, nil
}

// since returns the titles newer than version ver of the same collection, or
// everything if the device's copy isn't one these changes can be added to.
func (g *genreStore) since(base string, ver int64) []byte {
	delta := base == g.base && ver > 0 && ver <= g.ver
	movies := map[string]json.RawMessage{}
	for _, e := range g.entries {
		if !delta || e.rev > ver {
			movies[e.id] = e.raw
		}
	}
	out, _ := json.Marshal(map[string]any{"v": 2, "base": g.base, "ver": g.ver, "delta": delta, "movies": movies})
	return out
}

// PublishGenres offers the PC's collection and wakes long-polling devices if
// it is a new version.
func (s *Server) PublishGenres(doc []byte) error {
	g, err := parseGenres(doc)
	if err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.genres != nil && s.genres.base == g.base && s.genres.ver == g.ver {
		return nil
	}
	s.genres = g
	s.version++
	close(s.changed)
	s.changed = make(chan struct{})
	return nil
}

func (s *Server) handleGenres(w http.ResponseWriter, r *http.Request) {
	s.serveShared(w, r, "genres", func(req epgReq) ([]byte, int64) {
		s.mu.Lock()
		g := s.genres
		s.mu.Unlock()
		if g == nil {
			return nil, 0
		}
		return gzipped(g.since(req.Base, req.Since)), g.ver
	})
}

// PullGenres fetches what changed since pr.Since (see genreStore.since).
// Returns (nil, 0, nil) when the PC has nothing yet.
func PullGenres(ctx context.Context, pr PullRequest) ([]byte, int64, error) {
	return pullShared(ctx, pr, "genres")
}
