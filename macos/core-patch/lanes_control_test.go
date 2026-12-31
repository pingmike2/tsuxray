package yamabiko

import (
	"testing"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/yamabiko/internal/names"
)

// TsuXray local patch: lanes set to direct/block/proxy work in TUN mode as
// rules, the same as the local-proxy patch and the panel's lane choices.
func TestLaneControlTargetsInNameRules(t *testing.T) {
	d, err := conf.Parse([]byte(`
nodes = ["tsubasa://pw@203.0.113.1:443#home", "tsubasa://pw@203.0.113.2:443#away"]
active = "home"
tun-addr = "10.9.0.2/24"
[lanes]
apple = "direct"
ads = "block"
rest = "proxy"
video = "away"
[route]
rules = ["suffix,apple.com,apple", "suffix,ads.example,ads", "suffix,rest.example,rest", "suffix,video.example,video"]
`))
	if err != nil {
		t.Fatal(err)
	}
	rs, err := readRules(d, "", true)
	if err != nil {
		t.Fatal(err)
	}
	r := rs.where
	cases := []struct {
		name    string
		verdict names.Verdict
		lane    string
	}{
		{"www.apple.com", names.Direct, ""},
		{"ads.example", names.Block, ""},
		{"rest.example", names.Proxy, ""},
		{"video.example", names.Proxy, "video"},
	}
	for _, c := range cases {
		v, rule := r.Match(c.name)
		lane := ""
		if rule != nil {
			lane = rule.Lane
		}
		if v != c.verdict || lane != c.lane {
			t.Errorf("%s: got verdict=%v lane=%q, want verdict=%v lane=%q", c.name, v, lane, c.verdict, c.lane)
		}
	}
	if !isControlLane("direct") || !isControlLane("reject") || !isControlLane("proxy") || isControlLane("away") {
		t.Error("isControlLane mismatch")
	}
}
