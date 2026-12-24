package syncsvc

// What each profile has watched and its favorite movies and shows
// (WatchHistory in watch_history.dart). Devices send their changes inside the
// sealed snapshot of a pull; the PC app merges them and offers the result here.

import (
	"bytes"
	"context"
	"net/http"
	"time"
)

type watchedDoc struct {
	shared
	raw []byte
}

// PublishWatched offers the PC's history and wakes long-polling devices if it
// changed. The version is a time, so a device never takes the first one after
// a restart of the PC app for the one it has.
func (s *Server) PublishWatched(doc []byte) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.watched.ver != 0 && bytes.Equal(s.watched.raw, doc) {
		return
	}
	ver := max(time.Now().UnixMilli(), s.watched.ver+1)
	s.watched = watchedDoc{shared{gzipped(doc), ver}, append([]byte(nil), doc...)}
	s.version++
	close(s.changed)
	s.changed = make(chan struct{})
}

func (s *Server) handleWatched(w http.ResponseWriter, r *http.Request) {
	s.serveShared(w, r, "watched", func(epgReq) ([]byte, int64) {
		s.mu.Lock()
		defer s.mu.Unlock()
		return s.watched.blob, s.watched.ver
	})
}

// PullWatched fetches the PC's history; (nil, 0, nil) if it has none yet.
func PullWatched(ctx context.Context, pr PullRequest) ([]byte, int64, error) {
	return pullShared(ctx, pr, "watched")
}
