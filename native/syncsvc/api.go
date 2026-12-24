package syncsvc

import (
	"context"
	"encoding/json"
	"sync"
	"time"
)

// JSON facade for the C exports (one server per process).

var (
	srvMu sync.Mutex
	srv   *Server
)

func errJSON(err error) string {
	b, _ := json.Marshal(map[string]string{"error": err.Error()})
	return string(b)
}

func okJSON(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}

// ServerStartJSON starts (or keeps) the PC sync server. state is the
// ServerState JSON the app persisted ("" on first run).
func ServerStartJSON(state string) string {
	srvMu.Lock()
	defer srvMu.Unlock()
	if srv == nil {
		var st ServerState
		_ = json.Unmarshal([]byte(state), &st)
		s, err := NewServer(st)
		if err != nil {
			return errJSON(err)
		}
		if err := s.Start(DefaultHTTPPort); err != nil {
			return errJSON(err)
		}
		srv = s
	}
	return okJSON(srv.Status())
}

func withServer(f func(*Server) string) string {
	srvMu.Lock()
	s := srv
	srvMu.Unlock()
	if s == nil {
		return `{"running":false}`
	}
	return f(s)
}

func ServerPublishJSON(payload string) string {
	if !json.Valid([]byte(payload)) {
		return `{"error":"invalid payload"}`
	}
	return withServer(func(s *Server) string { s.Publish([]byte(payload)); return `{"ok":true}` })
}

func ServerStatusJSON() string {
	return withServer(func(s *Server) string { return okJSON(s.Status()) })
}

// ServerDecideJSON: {"pub":..., "action":"approve"|"deny"|"forget"}.
func ServerDecideJSON(req string) string {
	var r struct{ Pub, Action string }
	if err := json.Unmarshal([]byte(req), &r); err != nil {
		return errJSON(err)
	}
	return withServer(func(s *Server) string {
		switch r.Action {
		case "approve":
			s.Decide(r.Pub, true)
		case "deny":
			s.Decide(r.Pub, false)
		case "forget":
			s.Forget(r.Pub)
		}
		return okJSON(s.Status())
	})
}

// DiscoverJSON: {"broadcasts":["192.168.1.255"]} -> {"servers":[...]}.
func DiscoverJSON(req string) string {
	var r struct {
		Broadcasts []string `json:"broadcasts"`
	}
	_ = json.Unmarshal([]byte(req), &r)
	found, err := Discover(r.Broadcasts, 1500*time.Millisecond)
	if err != nil {
		return errJSON(err)
	}
	if found == nil {
		found = []Found{}
	}
	return okJSON(map[string]any{"servers": found})
}

// PublishEPGIfRunning hands a freshly loaded guide to paired devices (PC side).
func PublishEPGIfRunning(guideJSON string) {
	srvMu.Lock()
	s := srv
	srvMu.Unlock()
	if s == nil || len(guideJSON) == 0 || guideJSON[0] != '{' {
		return
	}
	var probe struct {
		Error string `json:"error"`
	}
	if json.Unmarshal([]byte(guideJSON), &probe) == nil && probe.Error == "" {
		s.PublishEPG([]byte(guideJSON))
	}
}

// EPGPullJSON returns the PC's guide JSON (same format as the local loader),
// {"none":true} when the PC has none yet, or {"error":...}. Blocking.
func EPGPullJSON(req string) string { return pullSharedJSON(req, PullEPG) }

// GenresPullJSON is the same for the TMDB data, but the answer holds only
// what changed since the version in the request ("delta":true).
func GenresPullJSON(req string) string { return pullSharedJSON(req, PullGenres) }

func GenresPublishJSON(genres string) string {
	return withServer(func(s *Server) string {
		if err := s.PublishGenres([]byte(genres)); err != nil {
			return errJSON(err)
		}
		return `{"ok":true}`
	})
}

// WatchedPullJSON returns the PC's watch history, as GenresPullJSON.
func WatchedPullJSON(req string) string { return pullSharedJSON(req, PullWatched) }

func WatchedPublishJSON(doc string) string {
	if !json.Valid([]byte(doc)) {
		return `{"error":"invalid watch history"}`
	}
	return withServer(func(s *Server) string { s.PublishWatched([]byte(doc)); return `{"ok":true}` })
}

func pullSharedJSON(req string, pull func(context.Context, PullRequest) ([]byte, int64, error)) string {
	var r PullRequest
	if err := json.Unmarshal([]byte(req), &r); err != nil {
		return errJSON(err)
	}
	got, _, err := pull(context.Background(), r)
	if err != nil {
		return errJSON(err)
	}
	if got == nil {
		return `{"none":true}`
	}
	return string(got)
}

// PullJSON performs one (optionally long-poll) pull. Blocking.
func PullJSON(req string) string {
	var r PullRequest
	if err := json.Unmarshal([]byte(req), &r); err != nil {
		return errJSON(err)
	}
	res, err := Pull(context.Background(), r)
	if err != nil {
		return errJSON(err)
	}
	return okJSON(res)
}
