package main

import (
	"crypto/tls"
	"fmt"
	"io"
	"net/http"
	"os"
	"time"

	"github.com/quic-go/quic-go"
	"github.com/quic-go/quic-go/http3"
)

func main() {
	if len(os.Args) < 3 {
		fmt.Fprintln(os.Stderr, "usage: gohttp <h1|h2|h3> <url>")
		os.Exit(2)
	}
	proto, url := os.Args[1], os.Args[2]
	tlsCfg := &tls.Config{InsecureSkipVerify: true, CurvePreferences: []tls.CurveID{tls.X25519}}
	var rt http.RoundTripper
	switch proto {
	case "h1":
		rt = &http.Transport{TLSClientConfig: tlsCfg, TLSNextProto: map[string]func(string, *tls.Conn) http.RoundTripper{}}
	case "h2":
		rt = &http.Transport{TLSClientConfig: tlsCfg, ForceAttemptHTTP2: true}
	case "h3":
		rt = &http3.Transport{TLSClientConfig: tlsCfg, QUICConfig: &quic.Config{}}
	default:
		fmt.Fprintln(os.Stderr, "unknown protocol")
		os.Exit(2)
	}
	client := &http.Client{Transport: rt}
	started := time.Now()
	resp, err := client.Get(url)
	if err != nil {
		fmt.Fprintf(os.Stderr, "request failed: %v\n", err)
		os.Exit(1)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)
	us := time.Since(started).Microseconds()
	fmt.Printf("%d %s %d %d\n", resp.StatusCode, resp.Proto, us, len(body))
}
