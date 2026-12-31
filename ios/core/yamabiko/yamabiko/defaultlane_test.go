package yamabiko

import (
	"net/netip"
	"testing"

	"github.com/AFK-in-RL/tsubasa/conf"
)

// TsuXray local patch: route.default-lane is the MATCH （漏网之鱼） fallback.
func TestDefaultLaneFallback(t *testing.T) {
	d, err := conf.Parse([]byte(`
nodes = ["tsubasa://pw@203.0.113.1:443#home", "tsubasa://pw@203.0.113.2:443#away"]
active = "home"
tun-addr = "10.9.0.2/24"
[lanes]
g1 = "away"
[route]
rules = ["cidr,198.51.100.0/24,g1"]
default-lane = "g1"
`))
	if err != nil {
		t.Fatal(err)
	}
	rs, err := readRules(d, "", true)
	if err != nil {
		t.Fatal(err)
	}
	routing := rs.routing(nil, nil)
	if got := routing.ofAddr(netip.MustParseAddr("192.0.2.9")); got != "g1" {
		t.Errorf("unmatched = %q, want fallback g1", got)
	}
	if got := routing.ofAddr(netip.MustParseAddr("198.51.100.9")); got != "g1" {
		t.Errorf("cidr rule = %q, want g1", got)
	}
	bad, _ := conf.Parse([]byte("[route]\ndefault-lane = \"nope\"\n"))
	if _, err := readRules(bad, "", true); err == nil {
		t.Error("unknown default-lane accepted")
	}
}
