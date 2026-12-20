package tsuxray

import (
	"os"
	"testing"
)

func TestTsubasaStatusHasStats(t *testing.T) {
	pw := os.Getenv("TSX_E2E_PASSWORD")
	if pw == "" {
		t.Skip("TSX_E2E_PASSWORD not set")
	}
	config := `nodes = ["tsubasa://` + pw + `@127.0.0.1:20000?obfs=tls#n1", "tsubasa://` + pw + `@127.0.0.1:20001?obfs=tls#n2"]
active = "n1"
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

[lanes]
g1 = "n2"

[route]
ipv6 = "block"
china-direct = true
rules = ["suffix,example.org,g1"]
`
	keys, err := DeriveTsubasaKeys(config)
	if err != nil {
		t.Fatalf("derive: %v", err)
	}
	if err := PrimeTsubasaKeys(keys); err != nil {
		t.Fatalf("prime: %v", err)
	}
	if _, err := StartTsubasa(config, t.TempDir(), &flow{}); err != nil {
		t.Fatalf("start: %v", err)
	}
	defer StopTsubasa()
	t.Logf("status: %s", TsubasaControl("GET", "/status", ""))
	t.Logf("lanes: %s", TsubasaControl("GET", "/names", ""))
}
