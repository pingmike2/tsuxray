package tsuxray

import (
	"os"
	"testing"
)

func TestTsubasaProbeLocal(t *testing.T) {
	pw := os.Getenv("TSX_E2E_PASSWORD")
	if pw == "" {
		t.Skip("TSX_E2E_PASSWORD not set")
	}
	nodes := `[{"name":"local","server":"127.0.0.1:20000","password":"` + pw + `","transport":"udp","obfs":true}]`
	t.Logf("%s", TsubasaProbe(nodes))
}
