package yamabiko

import (
	"testing"

	"github.com/AFK-in-RL/tsubasa/conf"
)

func TestSocksRouteLanesAndRules(t *testing.T) {
	doc, err := conf.Parse([]byte(`
nodes = ["tsubasa://pw@127.0.0.1:15301#A", "tsubasa://pw@127.0.0.1:15302#B"]
active = "A"
socks-listen = "127.0.0.1:1080"
[lanes]
yt = "B"
apple = "direct"
ads = "block"
home = "proxy"
[route]
domestic = "none"
direct = ["192.168.0.0/16"]
rules = [
  "suffix,youtube.com,yt",
  "suffix,apple.com,apple",
  "suffix,ads.example,ads",
  "suffix,cn.example,direct",
  "suffix,via.example,home",
  "cidr,203.0.113.0/24,yt",
  "cidr,198.51.100.0/24,direct",
]
`))
	if err != nil {
		t.Fatal(err)
	}
	r, err := newSocksRoute(doc, "")
	if err != nil {
		t.Fatal(err)
	}
	r.defaultExit = "A"
	cases := []struct {
		addr string
		kind socksKind
		exit string
	}{
		{"www.youtube.com:443", socksKindNode, "B"},
		{"www.apple.com:443", socksKindDirect, ""},
		{"x.ads.example:80", socksKindBlock, ""},
		{"a.cn.example:80", socksKindDirect, ""},
		{"a.via.example:80", socksKindNode, "A"},
		{"203.0.113.7:443", socksKindNode, "B"},
		{"198.51.100.7:443", socksKindDirect, ""},
		{"192.168.1.9:80", socksKindDirect, ""},
		{"example.org:443", socksKindNode, "A"},
	}
	for _, c := range cases {
		act := r.action(c.addr)
		if act.kind != c.kind || act.exit != c.exit {
			t.Errorf("action(%q) = kind %v exit %q (%s), want kind %v exit %q", c.addr, act.kind, act.exit, act, c.kind, c.exit)
		}
	}
}
