package vpn

import "testing"

// A fresh tunnel should come from another server when the region has one.
func TestRotateServers(t *testing.T) {
	a, b, c := WGServer{CN: "a"}, WGServer{CN: "b"}, WGServer{CN: "c"}
	order := func(s []WGServer) (out string) {
		for _, x := range s {
			out += x.CN
		}
		return
	}
	for _, tc := range []struct {
		in   []WGServer
		last string
		want string
	}{
		{[]WGServer{a, b, c}, "", "abc"},
		{[]WGServer{a, b, c}, "a", "bca"},
		{[]WGServer{a, b, c}, "gone", "abc"},
		{[]WGServer{a}, "a", "a"},
	} {
		if got := order(rotateServers(tc.in, tc.last)); got != tc.want {
			t.Errorf("last %q: got %s want %s", tc.last, got, tc.want)
		}
	}
}
