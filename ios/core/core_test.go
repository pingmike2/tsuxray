package tsuxray

import (
	"context"
	"fmt"
	"net"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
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
