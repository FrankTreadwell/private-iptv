package syncsvc

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"
)

func newKey(t *testing.T) string {
	k := make([]byte, 32)
	if _, err := rand.Read(k); err != nil {
		t.Fatal(err)
	}
	return b64.EncodeToString(k)
}

func TestPairApprovePullAndLongPoll(t *testing.T) {
	s, err := NewServer(ServerState{})
	if err != nil {
		t.Fatal(err)
	}
	if err := s.Start(0); err != nil {
		t.Fatal(err)
	}
	defer s.Stop()
	s.Publish([]byte(`{"playlist":"v1"}`))
	addr := "127.0.0.1:" + strconv.Itoa(s.port)
	ctx := context.Background()
	phone := newKey(t)

	// 1. Unknown device -> pending, with the same code the PC shows.
	r, err := Pull(ctx, PullRequest{Addr: addr, Priv: phone, Name: "Pixel"})
	if err != nil {
		t.Fatal(err)
	}
	if r.Status != "pending" || r.Code == "" || r.Payload != nil {
		t.Fatalf("want pending, got %+v", r)
	}
	st := s.Status()
	devs := st["devices"].([]Device)
	if len(devs) != 1 || devs[0].Code != r.Code || devs[0].Name != "Pixel" {
		t.Fatalf("PC side device: %+v (phone code %s)", devs, r.Code)
	}
	if len(st["state"].(ServerState).Devices) != 0 {
		t.Fatal("pending device must not be persisted")
	}

	// 2. Approve -> payload arrives, decrypted.
	s.Decide(devs[0].Pub, true)
	r, err = Pull(ctx, PullRequest{Addr: addr, Priv: phone, Name: "Pixel"})
	if err != nil || r.Status != "ok" || string(r.Payload) != `{"playlist":"v1"}` {
		t.Fatalf("approved pull: %+v %v", r, err)
	}
	pinned, ver := r.ServerPub, r.Version

	// 3. Long-poll wakes on publish.
	go func() { time.Sleep(200 * time.Millisecond); s.Publish([]byte(`{"playlist":"v2"}`)) }()
	start := time.Now()
	r, err = Pull(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: pinned, Known: ver, Wait: true})
	if err != nil || string(r.Payload) != `{"playlist":"v2"}` || r.Version != ver+1 {
		t.Fatalf("long poll: %+v %v", r, err)
	}
	if time.Since(start) > 5*time.Second {
		t.Fatal("long poll did not wake on publish")
	}

	// 4. Another device can't read anything; a wrong pin is refused.
	r, _ = Pull(ctx, PullRequest{Addr: addr, Priv: newKey(t)})
	if r.Status != "pending" || r.Payload != nil {
		t.Fatalf("stranger got %+v", r)
	}
	r, _ = Pull(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: newKey(t)})
	if r.Status != "mismatch" {
		t.Fatalf("wrong pin: %+v", r)
	}

	// 5. Revoked device is cut off.
	s.Decide(devs[0].Pub, false)
	r, _ = Pull(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: pinned})
	if r.Status != "denied" {
		t.Fatalf("revoked: %+v", r)
	}

	// 6. State round-trips: same PC key, approvals remembered.
	stJSON, _ := json.Marshal(s.Status()["state"])
	var st2 ServerState
	json.Unmarshal(stJSON, &st2)
	s2, _ := NewServer(st2)
	if b64.EncodeToString(s2.pub) != pinned || s2.devices[devs[0].Pub].Status != "denied" {
		t.Fatal("state did not round-trip")
	}
}

func TestPullRefusesPublicAddresses(t *testing.T) {
	if _, err := Pull(context.Background(), PullRequest{Addr: "8.8.8.8:47800", Priv: newKey(t)}); err == nil {
		t.Fatal("pulled from a public address")
	}
}

func TestDiscoverLoopback(t *testing.T) {
	s, _ := NewServer(ServerState{})
	if err := s.Start(0); err != nil {
		t.Fatal(err)
	}
	defer s.Stop()
	if s.udp == nil {
		t.Skip("discovery port busy")
	}
	found, err := Discover([]string{"127.0.0.1"}, time.Second)
	if err != nil {
		t.Fatal(err)
	}
	ok := false
	for _, f := range found {
		if f.Addr == "127.0.0.1:"+strconv.Itoa(s.port) && f.Pub == b64.EncodeToString(s.pub) {
			ok = true
		}
	}
	if !ok {
		t.Fatalf("server not discovered: %+v", found)
	}
}

func TestDiscoveryTargets(t *testing.T) {
	got := discoveryTargets([]string{"10.0.0.255", "10.0.0.255", "127.0.0.1", "nonsense", "::1"})
	// 255.255.255.255, 10.0.0.255, its 254 hosts, 127.0.0.1; no duplicates.
	if len(got) != 1+1+254+1 {
		t.Fatalf("got %d targets", len(got))
	}
	has := map[string]bool{}
	for _, ip := range got {
		has[ip.String()] = true
	}
	for _, want := range []string{"255.255.255.255", "10.0.0.255", "10.0.0.1", "10.0.0.87", "10.0.0.254", "127.0.0.1"} {
		if !has[want] {
			t.Errorf("missing %s", want)
		}
	}
	if has["10.0.0.0"] {
		t.Error("network address should not be probed")
	}
}

func TestGuideSharing(t *testing.T) {
	s, _ := NewServer(ServerState{})
	if err := s.Start(0); err != nil {
		t.Fatal(err)
	}
	defer s.Stop()
	addr := "127.0.0.1:" + strconv.Itoa(s.port)
	ctx := context.Background()
	phone := newKey(t)
	r, _ := Pull(ctx, PullRequest{Addr: addr, Priv: phone})
	s.Decide(s.Status()["devices"].([]Device)[0].Pub, true)
	r, err := Pull(ctx, PullRequest{Addr: addr, Priv: phone})
	if err != nil || r.Status != "ok" || r.EpgVer != 0 {
		t.Fatalf("before guide: %+v %v", r, err)
	}
	pin := r.ServerPub

	// No guide yet -> nothing, no error.
	if g, _, err := PullEPG(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: pin}); g != nil || err != nil {
		t.Fatalf("expected no guide: %q %v", g, err)
	}

	// Publishing wakes the long-poll and bumps epgVersion.
	guide := `{"channels":[[[1,2,"Show",""]]],"map":{"id:x":0},"programmes":1}`
	go func() { time.Sleep(150 * time.Millisecond); s.PublishEPG([]byte(guide)) }()
	r, err = Pull(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: pin, Known: r.Version, Wait: true})
	if err != nil || r.EpgVer != 1 {
		t.Fatalf("long-poll after guide: %+v %v", r, err)
	}
	g, ver, err := PullEPG(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: pin})
	if err != nil || string(g) != guide || ver != 1 {
		t.Fatalf("guide pull: %q %d %v", g, ver, err)
	}

	// Strangers and wrong pins get nothing.
	if g, _, err := PullEPG(ctx, PullRequest{Addr: addr, Priv: newKey(t), PinnedPub: pin}); err == nil || g != nil {
		t.Fatal("stranger got the guide")
	}
	if _, _, err := PullEPG(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: newKey(t)}); err == nil {
		t.Fatal("guide accepted under a wrong PC key")
	}
}

func TestGenreSharing(t *testing.T) {
	s, _ := NewServer(ServerState{})
	if err := s.Start(0); err != nil {
		t.Fatal(err)
	}
	defer s.Stop()
	ctx := context.Background()
	pr := PullRequest{Addr: "127.0.0.1:" + strconv.Itoa(s.port), Priv: newKey(t)}
	r, _ := Pull(ctx, pr)
	s.Decide(s.Status()["devices"].([]Device)[0].Pub, true)
	pr.PinnedPub = r.ServerPub
	if g, _, err := PullGenres(ctx, pr); g != nil || err != nil {
		t.Fatalf("expected none: %q %v", g, err)
	}
	s.PublishEPG([]byte(`{"channels":[]}`))
	publish := func(doc string) {
		t.Helper()
		if err := s.PublishGenres([]byte(doc)); err != nil {
			t.Fatal(err)
		}
	}
	// got returns the ids sent to a device that has version since of base.
	got := func(base string, since int64) (ids string, delta bool, ver int64) {
		t.Helper()
		p := pr
		p.Base, p.Since = base, since
		g, ver, err := PullGenres(ctx, p)
		var d struct {
			Base   string
			Ver    int64
			Delta  bool
			Movies map[string]json.RawMessage
		}
		if err != nil || json.Unmarshal(g, &d) != nil || d.Ver != ver {
			t.Fatalf("%q %d %v", g, ver, err)
		}
		var l []string
		for id := range d.Movies {
			l = append(l, id)
		}
		sort.Strings(l)
		return strings.Join(l, " "), d.Delta, ver
	}
	v1 := `{"v":2,"base":"a","ver":100,"movies":{"949":[20000,"en",[80,18],0,8.1,5,100],"-7":[20000,"en",[],null,0,0,90]}}`
	publish(v1)
	r, err := Pull(ctx, pr)
	if err != nil || r.GenresVer == 0 || r.EpgVer != 1 {
		t.Fatalf("%+v %v", r, err)
	}
	if ids, delta, ver := got("", 0); ids != "-7 949" || delta || ver != 100 || r.GenresVer != 100 {
		t.Fatal("a new device gets everything", ids, delta, ver)
	}
	publish(v1)
	if r2, _ := Pull(ctx, pr); r2.Version != r.Version {
		t.Fatal("the same version again must not wake devices")
	}
	publish(`{"v":2,"base":"a","ver":120,"movies":{"949":[20000,"en",[80,18],0,8.1,5,100],"-7":[20001,"en",[],20200101,7,9,120],"5":[20001,"en",[],0,0,0,115]}}`)
	if r2, _ := Pull(ctx, pr); r2.GenresVer != 120 || r2.Version <= r.Version {
		t.Fatalf("%+v", r2)
	}
	for _, c := range []struct {
		base  string
		since int64
		ids   string
		delta bool
	}{
		{"a", 100, "-7 5", true},
		{"a", 115, "-7", true},
		{"a", 120, "", true},
		{"a", 130, "-7 5 949", false}, // newer than the PC's (it lost some): start over
		{"b", 100, "-7 5 949", false}, // from another PC
	} {
		if ids, delta, _ := got(c.base, c.since); ids != c.ids || delta != c.delta {
			t.Errorf("%+v: got %q %v", c, ids, delta)
		}
	}
	if s.PublishGenres([]byte(`{"v":1,"movies":{}}`)) == nil {
		t.Fatal("no version")
	}
	stranger := pr
	stranger.Priv = newKey(t)
	if g, _, err := PullGenres(ctx, stranger); err == nil || g != nil {
		t.Fatal("stranger got the genres")
	}
}

func TestWatchedSharing(t *testing.T) {
	s, _ := NewServer(ServerState{})
	if err := s.Start(0); err != nil {
		t.Fatal(err)
	}
	defer s.Stop()
	ctx := context.Background()
	pr := PullRequest{Addr: "127.0.0.1:" + strconv.Itoa(s.port), Priv: newKey(t)}
	r, _ := Pull(ctx, pr)
	s.Decide(s.Status()["devices"].([]Device)[0].Pub, true)
	pr.PinnedPub = r.ServerPub
	if g, _, err := PullWatched(ctx, pr); g != nil || err != nil {
		t.Fatalf("expected none: %q %v", g, err)
	}
	doc := `{"v":1,"profiles":{"main":{"f|m||t949":[5,1]}}}`
	s.PublishWatched([]byte(doc))
	r, _ = Pull(ctx, pr)
	if g, ver, err := PullWatched(ctx, pr); string(g) != doc || err != nil || ver == 0 || ver != r.WatchVer {
		t.Fatalf("%q %d %v %+v", g, ver, err, r)
	}
	s.PublishWatched([]byte(doc))
	if r2, _ := Pull(ctx, pr); r2.Version != r.Version {
		t.Fatal("the same again must not wake devices")
	}
	s.PublishWatched([]byte(`{"v":1,"profiles":{}}`))
	if r2, _ := Pull(ctx, pr); r2.WatchVer <= r.WatchVer || r2.Version <= r.Version {
		t.Fatalf("%+v", r2)
	}
	pr.Priv = newKey(t)
	if g, _, err := PullWatched(ctx, pr); err == nil || g != nil {
		t.Fatal("a stranger got the history")
	}
}

func TestPublishEPGIgnoresErrors(t *testing.T) {
	srvMu.Lock()
	old := srv
	s, _ := NewServer(ServerState{})
	srv = s
	srvMu.Unlock()
	defer func() { srvMu.Lock(); srv = old; srvMu.Unlock() }()
	PublishEPGIfRunning(`{"error":"VPN is not connected"}`)
	if s.epg.ver != 0 {
		t.Fatal("published an error as a guide")
	}
	PublishEPGIfRunning(`{"channels":[],"map":{}}`)
	if s.epg.ver != 1 {
		t.Fatal("did not publish a guide")
	}
}

func TestDeviceSnapshots(t *testing.T) {
	s, _ := NewServer(ServerState{})
	if err := s.Start(0); err != nil {
		t.Fatal(err)
	}
	defer s.Stop()
	addr := "127.0.0.1:" + strconv.Itoa(s.port)
	ctx := context.Background()
	phone := newKey(t)
	snap := func() map[string]map[string]any { return s.Status()["snapshots"].(map[string]map[string]any) }

	// Unpaired: no pin, so nothing is sent; pending devices are ignored anyway.
	r, _ := Pull(ctx, PullRequest{Addr: addr, Priv: phone, Snapshot: `{"favorites":["a"]}`})
	pin := r.ServerPub
	Pull(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: pin, Snapshot: `{"favorites":["a"]}`})
	if len(snap()) != 0 {
		t.Fatal("stored a snapshot from an unapproved device")
	}
	pub := s.Status()["devices"].([]Device)[0].Pub
	s.Decide(pub, true)

	Pull(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: pin, Snapshot: `{"favorites":["good"]}`})
	Pull(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: pin, Snapshot: `{"favorites":[]}`})
	got := snap()[pub]
	if got["first"] != `{"favorites":["good"]}` || got["last"] != `{"favorites":[]}` {
		t.Fatalf("snapshots: %+v", got)
	}
	// Persisted state never contains them.
	stJSON, _ := json.Marshal(s.Status()["state"])
	if strings.Contains(string(stJSON), "good") {
		t.Fatal("snapshot leaked into persisted state")
	}
	s.Forget(pub)
	if len(snap()) != 0 {
		t.Fatal("snapshot kept after forgetting the device")
	}
}

// A real setup (dozens of favorites + pinned guides) is far bigger than 4 KB.
func TestLargeSnapshotAccepted(t *testing.T) {
	s, _ := NewServer(ServerState{})
	if err := s.Start(0); err != nil {
		t.Fatal(err)
	}
	defer s.Stop()
	addr := "127.0.0.1:" + strconv.Itoa(s.port)
	ctx := context.Background()
	phone := newKey(t)
	r, _ := Pull(ctx, PullRequest{Addr: addr, Priv: phone})
	s.Decide(s.Status()["devices"].([]Device)[0].Pub, true)
	favs := make([]string, 300)
	for i := range favs {
		favs[i] = fmt.Sprintf("PRIME: SOME LONG CHANNEL NAME %d ᴿᴬᵂ\u0001some.tvg.id.%d", i, i)
	}
	big, _ := json.Marshal(map[string]any{"backup": map[string]any{"favorites": favs}})
	if len(big) < 16000 {
		t.Fatalf("test snapshot too small: %d", len(big))
	}
	r, err := Pull(ctx, PullRequest{Addr: addr, Priv: phone, PinnedPub: r.ServerPub, Snapshot: string(big)})
	if err != nil || r.Status != "ok" {
		t.Fatalf("large snapshot pull failed: %+v %v", r, err)
	}
	if got := s.Status()["snapshots"].(map[string]map[string]any); len(got) != 1 {
		t.Fatal("large snapshot not stored")
	}
}
