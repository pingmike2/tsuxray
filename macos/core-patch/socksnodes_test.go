package yamabiko

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
)

func startSocksTestServer(t *testing.T, ctx context.Context, pw string) *net.UDPAddr {
	t.Helper()
	wire, err := relay.ListenUDP("127.0.0.1:0", false)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { wire.Close() })
	upstream, _ := net.ResolveUDPAddr("udp", "127.0.0.1:9")
	cfg := relay.Config{PSK: crypto.DerivePSK(pw), Win: sizing.Window{Lo: 312, Hi: 532}, MaxWire: 1452, Policy: sizing.Auto, Streams: true,
		Dial: func(ctx context.Context, network, addr string) (net.Conn, error) {
			return (&net.Dialer{}).DialContext(ctx, network, addr)
		}}
	go relay.NewServer(wire, upstream, cfg).Run(ctx)
	return wire.LocalAddr().(*net.UDPAddr)
}

func TestSocksModeNodesAndLanes(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	srvA := startSocksTestServer(t, ctx, "pw-a")
	srvB := startSocksTestServer(t, ctx, "pw-b")
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "hello-through-lane")
	}))
	defer target.Close()
	tu, _ := url.Parse(target.URL)
	targetAddr := tu.Host

	// Reserve a local port for the proxy.
	probe, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	proxyAddr := probe.Addr().String()
	probe.Close()

	var logs bytes.Buffer
	oldOut := log.Writer()
	log.SetOutput(&logs)
	defer log.SetOutput(oldOut)

	cfgText := fmt.Sprintf(`
nodes = ["tsubasa://pw-a@%s#A", "tsubasa://pw-b@%s#B"]
active = "A"
socks-listen = %q
verbose = true
[lanes]
lane-b = "B"
lane-direct = "direct"
lane-block = "block"
[route]
domestic = "none"
rules = ["domain,localhost,lane-b", "cidr,127.0.0.1/32,lane-direct", "domain,blocked.invalid,lane-block"]
`, srvA.String(), srvB.String(), proxyAddr)

	ready := make(chan net.Addr, 1)
	errc := make(chan error, 1)
	go func() { errc <- RunProxy(ctx, []byte(cfgText), func(a net.Addr) { ready <- a }) }()
	select {
	case a := <-ready:
		if a.String() != proxyAddr {
			t.Fatalf("proxy listens on %v, want %v", a, proxyAddr)
		}
	case err := <-errc:
		t.Fatalf("RunProxy: %v", err)
	case <-time.After(15 * time.Second):
		t.Fatal("proxy did not become ready")
	}

	proxyURL, _ := url.Parse("socks5://" + proxyAddr)
	client := &http.Client{Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL)}, Timeout: 10 * time.Second}
	resp, err := client.Get("http://localhost:" + portOf(t, targetAddr) + "/")
	if err != nil {
		t.Fatalf("GET via lane B: %v\nlogs:\n%s", err, logs.String())
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "hello-through-lane" {
		t.Fatalf("body via lane B = %q", body)
	}
	if !strings.Contains(logs.String(), "socks route localhost:") || !strings.Contains(logs.String(), "node:B") {
		t.Fatalf("lane B not chosen; logs:\n%s", logs.String())
	}

	// Direct rule: 127.0.0.1 goes direct (host net.Dialer).
	resp, err = client.Get("http://" + targetAddr + "/")
	if err != nil {
		t.Fatalf("GET direct: %v", err)
	}
	body, _ = io.ReadAll(resp.Body)
	resp.Body.Close()
	if string(body) != "hello-through-lane" {
		t.Fatalf("body direct = %q", body)
	}
	if !strings.Contains(logs.String(), "socks route "+targetAddr+" -> direct") {
		t.Fatalf("direct rule not logged; logs:\n%s", logs.String())
	}

	// Block rule: refused.
	_, err = client.Get("http://blocked.invalid:80/")
	if err == nil {
		t.Fatal("blocked.invalid was not refused")
	}
	if !strings.Contains(logs.String(), "blocked by rule") && !strings.Contains(logs.String(), "node:") && !strings.Contains(logs.String(), "-> block") {
		t.Fatalf("block rule not applied; logs:\n%s", logs.String())
	}

	cancel()
	select {
	case <-errc:
	case <-time.After(5 * time.Second):
		t.Fatal("RunProxy did not stop")
	}
}

func portOf(t *testing.T, hostport string) string {
	t.Helper()
	_, port, err := net.SplitHostPort(hostport)
	if err != nil {
		t.Fatal(err)
	}
	return port
}
