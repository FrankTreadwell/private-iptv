// piacli exercises the VPN core without Flutter (pure Go, no cgo needed).
//
//	piacli -regions
//	$env:PIA_USER="p1234567"; $env:PIA_PASS="..."; piacli -region auto -url http://provider/stream.m3u8
//
// It connects, prints status, prints the gateway URL to open in any player
// (e.g. `mpv <url>`), and keeps the tunnel up until Ctrl+C.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"net/url"
	"os"
	"os/signal"
	"time"

	"piacore/vpn"
)

func main() {
	listRegions := flag.Bool("regions", false, "list PIA WireGuard regions and exit")
	region := flag.String("region", "auto", "PIA region id or auto")
	stream := flag.String("url", "", "upstream stream URL to wrap")
	flag.Parse()

	if *listRegions {
		fmt.Println(vpn.RegionsJSON())
		return
	}
	start := time.Now()
	st := vpn.Default.Connect(vpn.Config{Username: os.Getenv("PIA_USER"), Password: os.Getenv("PIA_PASS"), Region: *region})
	fmt.Printf("connect took %s\n", time.Since(start).Round(time.Millisecond))
	printStatus(st)
	if !st.Healthy {
		os.Exit(1)
	}
	if *stream != "" {
		u, err := url.Parse(*stream)
		if err == nil {
			fmt.Printf("\nplay this URL: http://127.0.0.1:%d/g/%s/%s/%s%s\n", st.GatewayPort, st.GatewayToken, u.Scheme, u.Host, pathQ(u))
		}
	}
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, os.Interrupt)
	t := time.NewTicker(10 * time.Second)
	for {
		select {
		case <-sig:
			vpn.Disconnect()
			return
		case <-t.C:
			s := vpn.Default.Status()
			fmt.Printf("%s state=%s healthy=%v hs=%ds rx=%d tx=%d %s\n", time.Now().Format("15:04:05"), s.State, s.Healthy, s.HandshakeAgeSec, s.RxBytes, s.TxBytes, s.Error)
		}
	}
}

func pathQ(u *url.URL) string {
	p := u.EscapedPath()
	if p == "" {
		p = "/"
	}
	if u.RawQuery != "" {
		p += "?" + u.RawQuery
	}
	return p
}

func printStatus(s vpn.Status) {
	s.GatewayToken = "<redacted>"
	b, _ := json.MarshalIndent(s, "", "  ")
	fmt.Println(string(b))
}
