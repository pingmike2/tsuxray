package tsuxraycore

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
	"golang.org/x/net/proxy"
)

// flow is the adapter a VPN service would hold: it keeps what it is given.
type flow struct {
	mu    sync.Mutex
	given [][]byte
}

func (f *flow) WritePacket(p []byte) {
	f.mu.Lock()
	f.given = append(f.given, append([]byte(nil), p...))
	f.mu.Unlock()
}

func (f *flow) count() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.given)
}

// The calls a VPN service makes: the keys from the application, start with a
// configuration, stop.
func TestTsubasaStartStop(t *testing.T) {
	const password = "a test password, not used anywhere else"
	t.Setenv("TSUBASA_PASSWORD", "")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	srvConn, err := net.ListenUDP("udp", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer srvConn.Close()
	sink, err := net.ListenUDP("udp", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer sink.Close()
	go relay.NewServer(srvConn, sink.LocalAddr().(*net.UDPAddr), relay.Config{
		PSK: crypto.DerivePSK(password), Win: sizing.Window{}, MaxWire: 1452, Policy: sizing.Auto, Streams: true,
	}).Run(ctx)

	config := fmt.Sprintf(`exits = ["test=%s"]
password = %q
tun-addr = "10.9.0.2/24"
dns = ["198.51.100.53"]
window = "none"
calibrate = false

[route]
china-direct = false

[names]
auto = false
`, srvConn.LocalAddr(), password)

	keys, err := DeriveTsubasaKeys(config)
	if err != nil {
		t.Fatalf("DeriveTsubasaKeys: %v", err)
	}
	if err := PrimeTsubasaKeys(keys); err != nil {
		t.Fatalf("PrimeTsubasaKeys: %v", err)
	}
	adapter := &flow{}
	started := make(chan error, 1)
	go func() {
		settings, err := StartTsubasa(config, t.TempDir(), adapter)
		if err == nil {
			t.Logf("settings: %s", settings)
		}
		started <- err
	}()
	select {
	case err := <-started:
		if err != nil {
			t.Fatalf("StartTsubasa: %v", err)
		}
	case <-time.After(30 * time.Second):
		t.Fatal("StartTsubasa did not return")
	}
	if !TsubasaRunning() {
		t.Fatal("the tunnel is not running after StartTsubasa")
	}
	if problem := TsubasaLastError(); problem != "" {
		t.Fatalf("TsubasaLastError: %s", problem)
	}
	answer := TsubasaControl("GET", "/status", "")
	if !strings.Contains(answer, `"status":200`) {
		t.Fatalf("TsubasaControl: %s", answer)
	}
	StopTsubasa()
	if TsubasaRunning() {
		t.Fatal("the tunnel is still running after StopTsubasa")
	}
	_ = adapter.count()
	_ = TsubasaLogs()
}

// Xray runs in this process with a SOCKS5 inbound on the loopback; the
// extension's tun2socks carries the adapter's packets to it.
func TestXrayStartStop(t *testing.T) {
	backend, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer backend.Close()
	go http.Serve(backend, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.WriteString(w, "hello through xray")
	}))

	port, err := FreePorts(1, nil)
	if err != nil {
		t.Fatalf("FreePorts: %v", err)
	}
	xrayJSON := fmt.Sprintf(`{
  "log": {"loglevel": "warning"},
  "inbounds": [{
    "tag": "socks",
    "listen": "127.0.0.1",
    "port": %s,
    "protocol": "socks",
    "settings": {"auth": "noauth", "udp": true}
  }],
  "outbounds": [{"tag": "direct", "protocol": "freedom"}]
}`, port)
	if problem := StartXray(xrayJSON); problem != "" {
		t.Fatalf("StartXray: %s", problem)
	}
	defer StopXray()
	if !XrayRunning() {
		t.Fatal("Xray is not running after StartXray")
	}
	if version := XrayVersion(); version == "" {
		t.Fatal("XrayVersion is empty")
	} else {
		t.Logf("xray %s", version)
	}

	dialer, err := proxy.SOCKS5("tcp", "127.0.0.1:"+port, nil, proxy.Direct)
	if err != nil {
		t.Fatal(err)
	}
	transport := &http.Transport{Dial: dialer.Dial}
	client := &http.Client{Transport: transport, Timeout: 20 * time.Second}
	for i := 0; i < 50; i++ {
		response, err := client.Get("http://" + backend.Addr().String() + "/")
		if err == nil {
			body, _ := io.ReadAll(response.Body)
			_ = response.Body.Close()
			if string(body) != "hello through xray" {
				t.Fatalf("body = %q", body)
			}
			goto done
		}
		time.Sleep(200 * time.Millisecond)
	}
	t.Fatal("the request through the SOCKS5 inbound never arrived")
done:
	_ = url.URL{}
	if problem := StopXray(); problem != "" {
		t.Fatalf("StopXray: %s", problem)
	}
	if XrayRunning() {
		t.Fatal("Xray is still running after StopXray")
	}
}
