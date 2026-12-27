// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/tsubasa/subscribe"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/socks"
)

func TestComposeTOMLPreservesNewTransportFields(t *testing.T) {
	doc := mustDoc(t, `
password = "pw"
exits = ["tokyo=127.0.0.1:15300"]
tun-addr = "10.9.0.2/24"
transport = "faketcp-auto"
socks-listen = "127.0.0.1:1080"
reorder = false
reorder-hold = "25ms"
reorder-depth = 128
verbose = true

[route]
china-direct = false
direct = ["192.168.0.0/16"]
rules = ["cidr,8.8.8.0/24,direct"]
`)
	out := composeTOML(fieldsFromDoc(doc), doc.Str("password", ""))
	for _, want := range []string{
		`transport = "faketcp-auto"`,
		`socks-listen = "127.0.0.1:1080"`,
		`reorder   = false`,
		`reorder-hold = "25ms"`,
		`reorder-depth = 128`,
		`verbose  = true`,
		`rules = ["cidr,8.8.8.0/24,direct"]`,
	} {
		if !strings.Contains(out, want) {
			t.Fatalf("composed TOML missing %q:\n%s", want, out)
		}
	}
	if _, err := conf.Parse([]byte(out)); err != nil {
		t.Fatalf("composed TOML should parse: %v\n%s", err, out)
	}
}

func TestComposeTOMLRoundTripsLegacyServer(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	doc := mustDoc(t, `
password = "pw"
server = "127.0.0.1:15300"
active = "127.0.0.1:15300"
tun-addr = "10.9.0.2/24"
`)
	out := composeTOML(fieldsFromDoc(doc), doc.Str("password", ""))
	if !strings.Contains(out, `exits  = ["127.0.0.1:15300=127.0.0.1:15300"]`) {
		t.Fatalf("legacy server was not converted to a named exit:\n%s", out)
	}
	parsed, err := conf.Parse([]byte(out))
	if err != nil {
		t.Fatal(err)
	}
	if err := validateYamabikoDoc(parsed); err != nil {
		t.Fatalf("round-tripped config is invalid: %v\n%s", err, out)
	}
}

// The GUI saves its settings form by posting back what GET /config/fields gave
// it, which the control plane decodes into a fresh cfgFields and composes into
// TOML -- so a key cfgFields does not carry is silently dropped on every save.
func TestFieldsRoundTripFECTarget(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	const base = `
password = "pw"
server = "127.0.0.1:15300"
tun-addr = "10.9.0.2/24"

[fec]
enabled = true
`
	for _, c := range []struct {
		name, extra string
		want        float64 // 0: must stay unset
	}{
		{"set", "target = 0.0005\n", 0.0005},
		{"unset", "", 0},
	} {
		t.Run(c.name, func(t *testing.T) {
			doc := mustDoc(t, base+c.extra)
			b, err := json.Marshal(fieldsFromDoc(doc))
			if err != nil {
				t.Fatal(err)
			}
			var f cfgFields
			if err := decodeJSONStrict(b, &f); err != nil {
				t.Fatal(err)
			}
			out := composeTOML(f, doc.Str("password", ""))
			parsed, err := conf.Parse([]byte(out))
			if err != nil {
				t.Fatalf("composed TOML should parse: %v\n%s", err, out)
			}
			if got := parsed.Has("fec.target"); got != (c.want != 0) {
				t.Fatalf("fec.target present = %v, want %v:\n%s", got, c.want != 0, out)
			}
			if got := parsed.Float("fec.target", 0); got != c.want {
				t.Fatalf("fec.target = %v, want %v", got, c.want)
			}
			if err := validateYamabikoDoc(parsed); err != nil {
				t.Fatalf("round-tripped config is invalid: %v\n%s", err, out)
			}
		})
	}
}

// fec.harq is on unless the file turns it off, so a save through the settings form
// must write an off back as well as an on, and leave a file that never mentioned it on.
func TestFieldsRoundTripFECHARQ(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	for _, c := range []struct {
		name, line string
		want       bool
	}{
		{"on", "harq = true\n", true},
		{"off", "harq = false\n", false},
		{"unset", "", true},
	} {
		t.Run(c.name, func(t *testing.T) {
			doc := mustDoc(t, "password = \"pw\"\nserver = \"127.0.0.1:15300\"\n"+"tun-addr = \"10.9.0.2/24\"\n\n[fec]\nenabled = true\n"+c.line)
			b, err := json.Marshal(fieldsFromDoc(doc))
			if err != nil {
				t.Fatal(err)
			}
			var f cfgFields
			if err := decodeJSONStrict(b, &f); err != nil {
				t.Fatal(err)
			}
			out := composeTOML(f, "pw")
			parsed, err := conf.Parse([]byte(out))
			if err != nil {
				t.Fatalf("composed TOML should parse: %v\n%s", err, out)
			}
			// Read back with the opposite default: the saved file itself must say.
			if got := parsed.Bool("fec.harq", !c.want); got != c.want {
				t.Fatalf("fec.harq = %v after a save through the settings form, want %v:\n%s", got, c.want, out)
			}
			if err := validateYamabikoDoc(parsed); err != nil {
				t.Fatalf("round-tripped config is invalid: %v\n%s", err, out)
			}
		})
	}
}

// `dns` has three states that must survive the settings form apart: absent (the
// default resolvers), a list, and an empty list, which leaves the system's DNS
// alone. `route.ipv6` rides along.
func TestFieldsRoundTripDNSAndRouteIPv6(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	base := "password = pw\nserver = 127.0.0.1:15300\ntun-addr = 10.9.0.2/24\n"
	for _, c := range []struct {
		name, extra string
		wantDNS     []string
		wantBlock   bool
	}{
		{"unset", "", []string{"1.1.1.1", "8.8.8.8"}, true},
		{"a list", "dns = [\"9.9.9.9\"]\n", []string{"9.9.9.9"}, true},
		{"empty", "dns = []\n", nil, true},
		{"ipv6 direct", "dns = []\n[route]\nipv6 = \"direct\"\n", nil, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			doc, err := conf.Parse([]byte(base + c.extra))
			if err != nil {
				t.Fatal(err)
			}
			check := func(stage string, d *conf.Doc) {
				t.Helper()
				if err := validateYamabikoDoc(d); err != nil {
					t.Fatalf("%s: %v", stage, err)
				}
				servers, err := dnsServers(d)
				if err != nil {
					t.Fatalf("%s: %v", stage, err)
				}
				var got []string
				for _, s := range servers {
					got = append(got, s.String())
				}
				if strings.Join(got, ",") != strings.Join(c.wantDNS, ",") || blockIPv6(d) != c.wantBlock {
					t.Fatalf("%s: dns %v block-ipv6 %v, want %v and %v", stage, got, blockIPv6(d), c.wantDNS, c.wantBlock)
				}
			}
			check("as written", doc)
			back, err := conf.Parse([]byte(composeTOML(fieldsFromDoc(doc), "pw")))
			if err != nil {
				t.Fatal(err)
			}
			check("through the form", back)
		})
	}
	// A form that leaves `dns` out altogether must not switch it off.
	var f cfgFields
	if err := decodeJSONStrict([]byte(`{"tun_addr":"10.9.0.2/24","exits":["a=127.0.0.1:1"]}`), &f); err != nil {
		t.Fatal(err)
	}
	d, err := conf.Parse([]byte(composeTOML(f, "pw")))
	if err != nil {
		t.Fatal(err)
	}
	if servers, err := dnsServers(d); err != nil || len(servers) != 2 {
		t.Fatalf("a form without dns gave %v, %v; want the defaults", servers, err)
	}
}

func TestValidateRejectsBadDNSAndRouteIPv6(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	base := "password = pw\nserver = 127.0.0.1:15300\ntun-addr = 10.9.0.2/24\n"
	for name, extra := range map[string]string{
		"an IPv6 resolver":     "dns = [\"2606:4700:4700::1111\"]\n",
		"a hostname":           "dns = [\"dns.google\"]\n",
		"an unknown ipv6 mode": "[route]\nipv6 = \"tunnel\"\n",
	} {
		d, err := conf.Parse([]byte(base + extra))
		if err != nil {
			t.Fatal(err)
		}
		if validateYamabikoDoc(d) == nil {
			t.Errorf("%s was accepted", name)
		}
	}
}

// What a config says of the names desk survives the form, and what it leaves
// unsaid stays unsaid, so the defaults hold.
func TestFieldsRoundTripNames(t *testing.T) {
	full := mustDoc(t, `
password = "pw"
server = "198.51.100.1:443"
tun-addr = "10.9.0.2/24"

[route]
rules = ["suffix,example.com,direct", "cidr,8.8.8.0/24,direct"]

[names]
enabled = false
auto = false
remember = false
domestic = ["223.5.5.5"]
probe = []
subnet = "101.80.0.0/16"
`)
	again := mustDoc(t, composeTOML(fieldsFromDoc(full), "pw"))
	if err := validateYamabikoDoc(again); err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"names.enabled", "names.auto", "names.remember"} {
		if !again.Has(key) || again.Bool(key, true) {
			t.Errorf("%s lost or changed", key)
		}
	}
	if got := again.Strs("names.domestic"); len(got) != 1 || got[0] != "223.5.5.5" {
		t.Errorf("names.domestic = %v", got)
	}
	if !again.Has("names.probe") || len(again.Strs("names.probe")) != 0 {
		t.Errorf("an empty names.probe must stay written, and empty")
	}
	if again.Str("names.subnet", "") != "101.80.0.0/16" {
		t.Errorf("names.subnet = %q", again.Str("names.subnet", ""))
	}
	if got := again.Strs("route.rules"); len(got) != 2 {
		t.Errorf("route.rules = %v", got)
	}

	// Said nothing of: nothing written, and a client that sends none of the
	// fields does not turn the desk off.
	bare := mustDoc(t, "password = \"pw\"\nserver = \"198.51.100.1:443\"\ntun-addr = \"10.9.0.2/24\"\n")
	out := composeTOML(fieldsFromDoc(bare), "pw")
	if strings.Contains(out, "[names]") {
		t.Errorf("a [names] table appeared from nothing:\n%s", out)
	}
	var f cfgFields
	if err := json.Unmarshal([]byte(`{"tun_addr":"10.9.0.2/24","exits":["a=198.51.100.1:443"]}`), &f); err != nil {
		t.Fatal(err)
	}
	if strings.Contains(composeTOML(f, "pw"), "[names]") {
		t.Error("fields without the names ones wrote a [names] table")
	}
	nc, err := parseNamesConfig(mustDoc(t, composeTOML(f, "pw")))
	if err != nil || !nc.Enabled || !nc.Auto {
		t.Errorf("defaults after a partial form: %+v %v", nc, err)
	}
}

// Every setting yamabiko reads survives the settings form: a key the form
// does not carry would be dropped from the file the first time the panel
// saves it.
func TestFieldsKeepEveryKnownKey(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	key, _ := socks.NewKey()
	full := mustDoc(t, `
password = "pw"
exits = ["a=198.51.100.1:443"]
active = "a"
tun-addr = "10.9.0.2/24"
tun = "yb0"
tun-mtu = 1380
mtu = 1452
max-rate = "30M"
conn-window = "64M"
window = "auto"
policy = "auto"
calibrate = true
pmtu = true
keepalive = "15s"
hop = "10m"
report = "30s"
autotune = "1m"
verbose = true
metrics = "127.0.0.1:9302"
control = "127.0.0.1:9301"
transport = "faketcp"
tcp-sni = "example.com"
tcp-insecure = true
mode = "proxy"
socks-listen = "0.0.0.0:1080"
reorder = true
reorder-hold = "30ms"
reorder-depth = 512
paths = 2
dns = ["9.9.9.9"]
[fec]
enabled = true
gen = 16
min = 2
target = 0.001
harq = true
[cc]
enabled = true
compete = true
[obfs]
enabled = true
prefix = "tls"
[route]
domestic = "jp"
direct = ["192.0.2.0/24"]
rules = ["suffix,example.com,direct"]
ipv6 = "direct"
split = "client"
refresh = "6h"
[apps]
enabled = true
smart-dns = "1.1.1.1"
direct = ["a.exe"]
smart = ["b.exe"]
proxy = ["c.exe"]
[names]
enabled = true
auto = true
remember = true
domestic = ["223.5.5.5"]
probe = ["8.8.8.8"]
subnet = "101.80.0.0/24"
serve-stale = "2h"
[streams]
tcp = false
udp = true
http3 = true
[socks]
allow = ["100.64.0.0/10"]
no-key = ["192.168.1.50"]
[gateway]
enabled = false
lan = ["192.168.1.0/24"]
[mesh]
dir = "mesh"
find = false
[socks-keys]
phone = "`+key+`"
[subscription]
url = "https://example.com/sub"
updated = "2026-12-13T00:00:00Z"
nodes = ["tsubasa://pw@198.51.100.2:443#b"]
`)
	// nodes, which SOCKS mode does not take yet, in a config of their own; and
	// the look, which the obfuscation of the config above leaves no room for.
	withNodes := mustDoc(t, `
password = "pw"
nodes = ["tsubasa://pw@198.51.100.2:443#b"]
active = "b"
tun-addr = "10.9.0.2/24"
look = "quic"
look-name = "www.example.org"
[lanes]
g1 = "b"
[route]
default-lane = "g1"
`)
	// The test's configs must name every key yamabiko knows, or it tests less
	// than it says.
	for k := range knownKeys {
		// server and route.china-direct: the old spellings of exits and route.domestic
		if k != "server" && k != "route.china-direct" && !full.Has(k) && !withNodes.Has(k) {
			t.Errorf("the test config lacks %s", k)
		}
	}
	for _, doc := range []*conf.Doc{full, withNodes} {
		if err := validateYamabikoDoc(doc); err != nil {
			t.Fatal(err)
		}
		again := mustDoc(t, composeTOML(fieldsFromDoc(doc), "pw"))
		if err := validateYamabikoDoc(again); err != nil {
			t.Fatal(err)
		}
		for _, k := range doc.Keys() {
			if k == "cc.compete" || strings.HasPrefix(k, "tcp-") {
				continue // read from the files that have it and not used: no longer written
			}
			if !again.Has(k) {
				t.Errorf("%s was dropped", k)
				continue
			}
			if a, b := strings.Join(doc.Strs(k), ","), strings.Join(again.Strs(k), ","); a != b {
				t.Errorf("%s: %q became %q", k, a, b)
			}
		}
	}
}

// The form is given each node as fields and sends fields back. A node it did
// not change keeps its link as the file has it, written however it was, so
// that the subscription still knows it for its own; one it changed, and one
// it added, are written from the fields; a link pasted in whole is added;
// the password is never sent out and is set by sending one in.
func TestFieldsNodesAsFieldsAndThePassword(t *testing.T) {
	cfgPath := t.TempDir() + string(os.PathSeparator) + "yamabiko.toml"
	// The first link is written in an order of its own, which a link written
	// from fields would not have; and asks for the TCP channel that is gone.
	kept := "tsubasa://p%40w@198.51.100.1:443?sni=www.example.org&transport=tcp&obfs=tls#n1"
	original := "password = \"secret\"\ntun-addr = \"10.9.0.2/24\"\nactive = \"n1\"\n" +
		"nodes = [\"" + kept + "\", \"tsubasa://b@198.51.100.2:15300#n2\"]\n\n" +
		"[subscription]\nurl = \"https://sub.example/list\"\nupdated = \"2026-12-12T03:04:05Z\"\nnodes = [\"" + kept + "\"]\n"
	if err := os.WriteFile(cfgPath, []byte(original), 0o600); err != nil {
		t.Fatal(err)
	}
	addr := freeTCPAddr(t)
	stop, _, err := runControl(addr, &fakeControlTransport{}, []string{"n1"}, cfgPath, nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()
	get := func() map[string]any {
		t.Helper()
		resp, err := http.Get("http://" + addr + "/config/fields")
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var f map[string]any
		if err := json.NewDecoder(resp.Body).Decode(&f); err != nil {
			t.Fatal(err)
		}
		return f
	}
	post := func(f map[string]any) (int, string) {
		t.Helper()
		b, _ := json.Marshal(f)
		resp, err := http.Post("http://"+addr+"/config/fields", "application/json", bytes.NewReader(b))
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		body, _ := io.ReadAll(resp.Body)
		return resp.StatusCode, string(body)
	}
	written := func() *conf.Doc {
		t.Helper()
		d, err := conf.ParseFile(cfgPath)
		if err != nil {
			t.Fatal(err)
		}
		return d
	}

	f := get()
	if _, sent := f["password"]; sent || f["has_password"] != true {
		t.Fatalf("password sent out, or not said to be there: password %v, has_password %v", f["password"], f["has_password"])
	}
	specs, _ := f["node_specs"].([]any)
	if len(specs) != 2 {
		t.Fatalf("node_specs = %v", f["node_specs"])
	}
	first := specs[0].(map[string]any)
	for k, want := range map[string]any{"name": "n1", "server": "198.51.100.1:443", "password": "p@w", "transport": "udp", "obfs": true, "obfs_prefix": "tls", "sni": "", "look": ""} {
		if first[k] != want {
			t.Errorf("first node's %s = %v, want %v", k, first[k], want)
		}
	}

	// What holds where a key is left out, in the program's own figures.
	defaults, _ := f["defaults"].(map[string]any)
	codes, _ := defaults["countries"].([]any)
	if len(codes) < 200 || !slices.Contains(codes, any("cn")) || !slices.Contains(codes, any("jp")) {
		t.Errorf("the countries a form may choose: %d of them", len(codes))
	}
	delete(defaults, "countries")
	if got, _ := json.Marshal(defaults); string(got) != `{"dns":["1.1.1.1","8.8.8.8"],"names_domestic":["223.5.5.5","119.29.29.29"],"names_probe":["8.8.8.8","8.8.4.4"],"names_serve_stale":"1h0m0s","names_subnet":"101.80.0.0/24","route_refresh":"24h0m0s"}` {
		t.Errorf("defaults = %s", got)
	}

	// Sent back as it came: the file's links are the file's still.
	if code, body := post(f); code != http.StatusOK {
		t.Fatalf("unchanged form: %d %s", code, body)
	}
	if got := written().Strs("nodes"); !reflect.DeepEqual(got, []string{kept, "tsubasa://b@198.51.100.2:15300#n2"}) {
		t.Fatalf("an unchanged form wrote the nodes as %q", got)
	}
	if written().Str("password", "") != "secret" {
		t.Fatalf("an unchanged form changed the password")
	}

	// The second node renamed and moved to TCP, a third made in the form, a
	// fourth pasted as a link; the first untouched.
	f = get()
	specs = f["node_specs"].([]any)
	second := specs[1].(map[string]any)
	second["name"], second["transport"] = "osaka", "faketcp"
	f["node_specs"] = append(specs, map[string]any{"name": "new", "server": "198.51.100.3:443", "password": "c d", "transport": "udp", "obfs": true, "obfs_prefix": "tls"})
	f["nodes"] = []string{"tsubasa://e@198.51.100.4:443#pasted", kept}
	f["password"] = "another"
	if code, body := post(f); code != http.StatusOK {
		t.Fatalf("changed form: %d %s", code, body)
	}
	d := written()
	nodes := d.Strs("nodes")
	if len(nodes) != 4 || nodes[0] != kept || nodes[3] != "tsubasa://e@198.51.100.4:443#pasted" {
		t.Fatalf("nodes = %q", nodes)
	}
	for i, want := range []subscribe.Node{
		{Name: "osaka", Server: "198.51.100.2:15300", Password: "b", Transport: "faketcp"},
		{Name: "new", Server: "198.51.100.3:443", Password: "c d", Transport: "udp", Obfs: true, ObfsPrefix: "tls"},
	} {
		got, err := subscribe.ParseURI(nodes[1+i])
		if err != nil || got != want {
			t.Errorf("node %d: %q reads as %+v (%v), want %+v", 1+i, nodes[1+i], got, err, want)
		}
	}
	if d.Str("password", "") != "another" {
		t.Errorf("password = %q, want the one sent in", d.Str("password", ""))
	}
	if got := d.Strs("subscription.nodes"); !reflect.DeepEqual(got, []string{kept}) {
		t.Errorf("the subscription's own nodes = %q", got)
	}

	// Every node taken away: an empty list is a list, not the absence of one.
	f = get()
	f["node_specs"] = []any{}
	f["nodes"] = []string{}
	f["exits"] = []string{"a=198.51.100.9:15300"}
	f["active"] = "a"
	if code, body := post(f); code != http.StatusOK {
		t.Fatalf("form without nodes: %d %s", code, body)
	}
	if got := written().Strs("nodes"); len(got) != 0 {
		t.Errorf("nodes left after all were taken away: %q", got)
	}

	// A form that knows nothing of node_specs sends links alone, and they
	// are the nodes.
	f = get()
	delete(f, "node_specs")
	f["nodes"] = []string{"tsubasa://z@198.51.100.7:443#plain"}
	f["exits"] = []string{}
	f["active"] = "plain"
	if code, body := post(f); code != http.StatusOK {
		t.Fatalf("form with links alone: %d %s", code, body)
	}
	if got := written().Strs("nodes"); !reflect.DeepEqual(got, []string{"tsubasa://z@198.51.100.7:443#plain"}) {
		t.Errorf("nodes = %q", got)
	}

	// A node whose fields make no link is refused, and the file stays.
	before, _ := os.ReadFile(cfgPath)
	f = get()
	f["node_specs"] = []any{map[string]any{"name": "bad", "server": "no-port", "password": "x", "transport": "udp"}}
	if code, _ := post(f); code != http.StatusBadRequest {
		t.Fatalf("a node without a port: %d, want 400", code)
	}
	if after, _ := os.ReadFile(cfgPath); string(after) != string(before) {
		t.Fatalf("a refused form changed the file")
	}
}
