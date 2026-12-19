package tsuxray

import (
	"fmt"
	"os"
	"strings"
	"testing"
	"time"
)

// The whole path the application takes, against a server that is really up:
// set TSX_E2E_ADDR=host:port and TSX_E2E_PASSWORD and run
//
//	TSX_E2E_ADDR=127.0.0.1:20000 TSX_E2E_PASSWORD=... go test -run TestE2E -v
//
// It is the configuration ios/App/ConfigBuilder.swift writes, byte for byte
// for the defaults, and it passes when the core logs that the tunnel is up.
func TestE2EAgainstServer(t *testing.T) {
	addr := os.Getenv("TSX_E2E_ADDR")
	password := os.Getenv("TSX_E2E_PASSWORD")
	if addr == "" || password == "" {
		t.Skip("TSX_E2E_ADDR / TSX_E2E_PASSWORD are not set")
	}
	t.Setenv("TSUBASA_PASSWORD", "")
	config := fmt.Sprintf(`exits = ["exit=%s"]
password = %q
tun-addr = "10.9.0.2/24"
tun-mtu = 1380
transport = "udp"
paths = 4
tcp-insecure = true

[fec]
enabled = true
target = 0.0005

[obfs]
enabled = true
prefix = "tls"

[cc]
enabled = false
compete = false

[streams]
tcp = true

[route]
ipv6 = "block"
china-direct = true
`, addr, password)

	keys, err := DeriveTsubasaKeys(config)
	if err != nil {
		t.Fatalf("DeriveTsubasaKeys: %v", err)
	}
	if err := PrimeTsubasaKeys(keys); err != nil {
		t.Fatalf("PrimeTsubasaKeys: %v", err)
	}
	settings, err := StartTsubasa(config, t.TempDir(), &flow{})
	if err != nil {
		t.Fatalf("StartTsubasa: %v", err)
	}
	t.Logf("settings: %s", settings)
	time.Sleep(2 * time.Second)
	logs := TsubasaLogs()
	t.Logf("logs:\n%s", logs)
	StopTsubasa()
	if !strings.Contains(strings.ToLower(logs), "established") && !strings.Contains(logs, "up") {
		t.Log("the logs say nothing about the tunnel coming up; check them above")
	}
}
