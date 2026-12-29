package yamabiko

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/subscribe"
)

// TsuXray local patch (build68 / core 313.05, kept through 313.33): the IPA share link carries
// x-transport/look/sni/fec/cc/streams/hop (+hello since 313). The core's own
// link parser knows only transport/obfs/sni/look/hello/via/ip/also; the rest
// is translated by the app (Models.tsubasaCoreURI + ConfigBuilder sections).
// These tests pin both halves with dummy credentials so a core bump that
// starts rejecting or silently dropping a field is caught here, not on device.

func TestIPA313CoreURIsParse(t *testing.T) {
	// What Models.tsubasaCoreURI emits for each x-transport value in a share
	// link (auto -> faketcp-auto, tcp -> faketcp, udp omitted).
	cases := []struct {
		uri       string
		transport string
		look      string
		sni       string
		hello     string
		obfs      bool
	}{
		{"tsubasa://dummy@203.0.113.10:443?transport=faketcp-auto&look=quic&sni=www.fastly.com&hello=browser#dummy", "faketcp-auto", "quic", "www.fastly.com", "browser", false},
		// 313.33 server -link with no look-name: quic look picks among the sites itself.
		{"tsubasa://dummy@203.0.113.10:443?transport=faketcp-auto&look=quic&hello=browser#dummy", "faketcp-auto", "quic", "", "browser", false},
		{"tsubasa://dummy@203.0.113.10:443?look=quic&sni=www.fastly.com&hello=browser#dummy", "udp", "quic", "www.fastly.com", "browser", false},
		{"tsubasa://dummy@203.0.113.10:443?transport=faketcp&look=tls&sni=www.fastly.com&hello=browser#dummy", "faketcp", "tls", "www.fastly.com", "browser", false},
		{"tsubasa://dummy@203.0.113.10:443?transport=faketcp&obfs=tls#dummy", "faketcp", "", "", "", true},
		{"tsubasa://dummy@203.0.113.10:443?obfs=tls#dummy", "udp", "", "", "", true},
		// Legacy pre-312 link fed straight to the core: tcp maps to udp and a
		// tls look becomes quic (subscribe.ParseURI), it does not reject.
		{"tsubasa://dummy@203.0.113.10:443?transport=tcp&look=tls&sni=www.fastly.com#dummy", "udp", "quic", "www.fastly.com", "", false},
	}
	for _, c := range cases {
		n, err := subscribe.ParseURI(c.uri)
		if err != nil {
			t.Errorf("%s: %v", c.uri, err)
			continue
		}
		if n.Transport != c.transport || n.Look != c.look || n.SNI != c.sni || n.Hello != c.hello || n.Obfs != c.obfs {
			t.Errorf("%s: got %+v", c.uri, n)
		}
		// Round trip keeps hello/look/sni (URI() is the inverse).
		again, err := subscribe.ParseURI(n.URI())
		if err != nil || again != n {
			t.Errorf("%s: round trip %+v err %v", c.uri, again, err)
		}
	}
}

func TestIPA313ShareLinkFedDirectlyDropsAppFields(t *testing.T) {
	// The IPA share-link format itself, fed to the core parser unchanged:
	// x-transport/fec/cc/streams/hop are unknown keys and are silently
	// dropped (transport falls back to udp). This is why the app must
	// translate; it is not a rejection, so nothing warns the user.
	n, err := subscribe.ParseURI("tsubasa://dummy@203.0.113.10:443?x-transport=faketcp-auto&look=quic&sni=www.google.com&fec=1&cc=auto&streams=1&hop=10m&hello=browser#dummy")
	if err != nil {
		t.Fatal(err)
	}
	if n.Transport != "udp" {
		t.Errorf("x-transport honoured by core parser: transport=%q (update the app translation notes)", n.Transport)
	}
	if n.Look != "quic" || n.SNI != "www.google.com" || n.Hello != "browser" {
		t.Errorf("look/sni/hello not kept: %+v", n)
	}
}

func TestIPA313LinkRejections(t *testing.T) {
	bad := []string{
		"tsubasa://dummy@203.0.113.10:443?transport=faketcp&look=quic&sni=www.fastly.com#dummy", // quic look not under faketcp
		"tsubasa://dummy@203.0.113.10:443?look=tls&sni=www.fastly.com#dummy",                    // tls look needs faketcp
		"tsubasa://dummy@203.0.113.10:443?look=quic&sni=www.fastly.com&obfs=tls#dummy",          // look + obfs
		"tsubasa://dummy@203.0.113.10:443?transport=auto#dummy",                                 // core has no auto (app maps it)
		"tsubasa://dummy@203.0.113.10:443?obfs=banana#dummy",
	}
	for _, uri := range bad {
		if _, err := subscribe.ParseURI(uri); err == nil {
			t.Errorf("%s: accepted, want rejection", uri)
		}
	}
	// sni without a look is dropped, not rejected; hello without a look is
	// kept in the node but only takes effect with a look (nodes.go TwoKeys).
	n, err := subscribe.ParseURI("tsubasa://dummy@203.0.113.10:443?obfs=tls&sni=www.fastly.com&hello=browser#dummy")
	if err != nil || n.SNI != "" || n.Hello != "browser" {
		t.Errorf("sni/hello without look: %+v err %v", n, err)
	}
}

// The config ConfigBuilder.yamabikoNodesConfig writes for a look node with
// fec/cc/streams/hop set, plus one lane and representative online-rule lines.
func TestIPA313GeneratedConfigValidates(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	config := `
nodes = ["tsubasa://dummy@203.0.113.10:443?transport=faketcp-auto&look=quic&sni=www.fastly.com&hello=browser#dummy", "tsubasa://dummy2@203.0.113.11:443?obfs=tls#lane-node"]
active = "dummy"
password = "dummy"
tun-addr = "10.9.0.2/24"
mode = "adapter"
dns = ["223.5.5.5", "119.29.29.29"]
hop = "10m"
tun-mtu = 1280
paths = 4
keepalive = "60s"
reorder-depth = 64
conn-window = "3M"
[fec]
enabled = true
gen = 8
harq = true
target = 0.0005
[obfs]
enabled = false
[cc]
enabled = false
[streams]
tcp = true
udp = false
[lanes]
g1 = "lane-node"
[route]
ipv6 = "direct"
domestic = "cn"
direct = ["10.0.0.0/8", "192.168.0.0/16"]
split = "client"
rules = ["suffix,youtube.com,g1", "domain,example.com,direct", "keyword,tracker,block", "cidr,91.108.0.0/16,g1", "cidr,2400::/12,direct"]
`
	doc, err := conf.Parse([]byte(config))
	if err != nil {
		t.Fatal(err)
	}
	if err := validateYamabikoDoc(doc); err != nil {
		t.Fatalf("313 parser rejects generated config: %v", err)
	}
	nodes, err := nodesFromDoc(doc)
	if err != nil || len(nodes) != 2 {
		t.Fatalf("nodesFromDoc: %v %+v", err, nodes)
	}
	if nodes[0].Transport != "faketcp-auto" || nodes[0].Look != "quic" ||
		nodes[0].SNI != "www.fastly.com" || nodes[0].Hello != "browser" {
		t.Errorf("look node fields lost: %+v", nodes[0])
	}
	f := fieldsFromDoc(doc)
	if f.Hop != "10m" || !f.FECEnabled || f.FECGen != 8 || !f.FECHARQ || f.CCEnabled ||
		f.StreamsTCP == nil || !*f.StreamsTCP || f.StreamsUDP == nil || *f.StreamsUDP ||
		f.ObfsPrefix != "" || f.Paths != 4 {
		t.Errorf("fec/cc/streams/hop fields lost: %+v", f)
	}
	// The form round trip must not resurrect obfs prefix="tls" (313 fingerprint).
	if out := composeTOML(f, "dummy"); strings.Contains(out, `prefix = "tls"`) {
		t.Errorf("composeTOML writes obfs prefix tls:\n%s", out)
	}
}

// Every line of the online grouped rules (ryty1 rules/groups, v11), converted
// the way Models.ManualRule.yamabikoLine converts it, must validate in one
// config. Skipped when the rules tree is not beside this checkout (the app
// fetches them online; they are not vendored here).
func TestIPA313OnlineRulesValidate(t *testing.T) {
	dir := os.Getenv("TSX_RULES_DIR")
	if dir == "" {
		t.Skip("TSX_RULES_DIR not set (point it at a rules/groups checkout)")
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		t.Skip(err)
	}
	// Group order/actions mirror OnlineRuleGroups.specs.
	actions := map[string]string{
		"global-reject": "block", "app-purify": "block", "honor-of-kings": "g1",
		"global-direct": "direct", "microsoft": "g1", "apple": "direct",
		"telegram": "g1", "openai": "g1", "antigravity": "g1", "youtube": "g1",
		"netflix": "g1", "tiktok": "g1", "foreign-media": "g1",
	}
	var lines []string
	dropped := map[string]int{}
	for _, e := range entries {
		slug := strings.TrimSuffix(e.Name(), ".txt")
		way, ok := actions[slug]
		if !ok {
			continue
		}
		raw, err := os.ReadFile(filepath.Join(dir, e.Name()))
		if err != nil {
			t.Fatal(err)
		}
		for _, line := range strings.Split(string(raw), "\n") {
			line = strings.TrimSpace(line)
			if line == "" || strings.HasPrefix(line, "#") {
				continue
			}
			parts := strings.Split(line, ",")
			if len(parts) < 2 {
				dropped["malformed"]++
				continue
			}
			kind, value := strings.ToUpper(parts[0]), parts[1]
			switch kind {
			case "DOMAIN":
				lines = append(lines, "domain,"+value+","+way)
			case "DOMAIN-SUFFIX":
				lines = append(lines, "suffix,"+value+","+way)
			case "DOMAIN-KEYWORD":
				lines = append(lines, "keyword,"+value+","+way)
			case "IP-CIDR", "IP-CIDR6":
				if strings.Contains(value, ":") && way == "direct" {
					dropped["cidr6-direct"]++ // yamabikoLine skips these
					continue
				}
				lines = append(lines, "cidr,"+value+","+way)
			default: // GEOIP / GEOSITE: no yamabiko line (domestic=cn covers GEOIP,CN)
				dropped[kind]++
			}
		}
	}
	if len(lines) < 500 {
		t.Fatalf("only %d rule lines converted (dropped %v)", len(lines), dropped)
	}
	t.Logf("converted %d lines, dropped %v", len(lines), dropped)
	var b strings.Builder
	b.WriteString("nodes = [\"tsubasa://dummy@203.0.113.10:443?obfs=tls#dummy\"]\nactive = \"dummy\"\npassword = \"dummy\"\ntun-addr = \"10.9.0.2/24\"\nmode = \"adapter\"\npaths = 4\n[lanes]\ng1 = \"dummy\"\n[route]\nipv6 = \"direct\"\ndomestic = \"cn\"\nsplit = \"client\"\nrules = [")
	for i, l := range lines {
		if i > 0 {
			b.WriteString(", ")
		}
		b.WriteString(quote(l))
	}
	b.WriteString("]\n")
	doc, err := conf.Parse([]byte(b.String()))
	if err != nil {
		t.Fatal(err)
	}
	if err := validateYamabikoDoc(doc); err != nil {
		t.Fatalf("313 parser rejects online rules config: %v", err)
	}
}

func quote(s string) string { return "\"" + s + "\"" }

// Boundary/legacy probes: log what the 313 parser does with values an older
// build or a hand-edited config might still contain.
func TestIPA313BoundaryProbes(t *testing.T) {
	base := "nodes = [\"tsubasa://dummy@203.0.113.10:443?obfs=tls#dummy\"]\nactive = \"dummy\"\npassword = \"dummy\"\ntun-addr = \"10.9.0.2/24\"\nmode = \"adapter\"\npaths = 4\n"
	cases := map[string]string{
		"obfs prefix tls (legacy)":   "[obfs]\nenabled = true\nprefix = \"tls\"\n",
		"obfs prefix none":           "[obfs]\nenabled = true\nprefix = \"none\"\n",
		"streams udp true":           "[streams]\ntcp = true\nudp = true\nhttp3 = true\n",
		"cc enabled":                 "[cc]\nenabled = true\n",
		"fec gen0 harq false":        "[fec]\nenabled = true\ngen = 0\nharq = false\ntarget = 0\n",
		"hop 0":                      "hop = \"0\"\n",
		"hop invalid":                "hop = \"banana\"\n",
		"top transport auto":         "transport = \"auto\"\n",
		"top transport tcp":          "transport = \"tcp\"\n",
		"paths 5":                    "paths = 5\n",
		"rule geosite":               "[route]\nrules = [\"geosite,category-ads-all,block\"]\n",
		"rule geoip":                 "[route]\nrules = [\"geoip,cn,direct\"]\n",
		"rule cidr6 lane":            "[lanes]\ng1 = \"dummy\"\n[route]\nrules = [\"cidr,2400::/12,g1\"]\n",
		"rule cidr6 direct":          "[route]\nrules = [\"cidr,2400::/12,direct\"]\n",
		"unknown key x-transport":    "x-transport = \"auto\"\n",
		"look top-level google name": "look = \"quic\"\nlook-name = \"www.google.com\"\n[obfs]\nenabled = false\n",
	}
	// paths=5 case needs the base paths line removed to avoid a duplicate key.
	for name, extra := range cases {
		cfg := base + extra
		if name == "paths 5" {
			cfg = strings.Replace(base, "paths = 4\n", "", 1) + extra
		}
		doc, err := conf.Parse([]byte(cfg))
		if err != nil {
			t.Logf("%-28s parse error: %v", name, err)
			continue
		}
		t.Logf("%-28s validate: %v", name, validateYamabikoDoc(doc))
	}
}

// build70: hello=browser must actually reach the handshake, identically
// for connecting (shapeNode) and probing (probeConfig), and only inside
// a look. Round trip: share link -> core URI -> node -> both configs.
func TestHelloBrowserTwoKeysConnectAndProbe(t *testing.T) {
	cases := []struct {
		uri  string
		want bool
	}{
		{"tsubasa://dummy@203.0.113.10:443?transport=faketcp-auto&look=quic&sni=www.fastly.com&hello=browser#dummy", true},
		{"tsubasa://dummy@203.0.113.10:443?transport=faketcp&look=tls&sni=www.fastly.com&hello=browser#dummy", true},
		{"tsubasa://dummy@203.0.113.10:443?transport=faketcp-auto&look=quic&sni=www.fastly.com#dummy", false},
		{"tsubasa://dummy@203.0.113.10:443?obfs=tls&hello=browser#dummy", false}, // no look: no browser hello exists
	}
	for _, c := range cases {
		n, err := subscribe.ParseURI(c.uri)
		if err != nil {
			t.Fatalf("%s: %v", c.uri, err)
		}
		// Round trip through the node's own URI keeps the verdict.
		again, err := subscribe.ParseURI(n.URI())
		if err != nil || twoKeys(again) != c.want {
			t.Errorf("%s: round trip twoKeys=%v err %v", c.uri, twoKeys(again), err)
		}
		conn := shapeNode(relay.Config{}, n, pskFor("dummy")).Cfg
		probe := probeConfig(n, "dummy")
		if conn.TwoKeys != c.want || probe.TwoKeys != c.want {
			t.Errorf("%s: connect TwoKeys=%v probe TwoKeys=%v, want %v", c.uri, conn.TwoKeys, probe.TwoKeys, c.want)
		}
		if conn.Look != probe.Look || conn.LookName != probe.LookName {
			t.Errorf("%s: connect look %q/%q != probe %q/%q", c.uri, conn.Look, conn.LookName, probe.Look, probe.LookName)
		}
	}
}
