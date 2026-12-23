package tsuxray

import (
	"context"
	"fmt"
	"net"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
)

// The application writes the tunnel's configuration as TOML (see
// ios/App/ConfigBuilder.swift, yamabikoConfig). This is that text, byte for
// byte for a tsubasa node with the defaults, to catch a key the core refuses.
func TestSwiftYamabikoConfigIsAccepted(t *testing.T) {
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
		Obfs: true, ObfsPrefix: "tls",
	}).Run(ctx)

	config := fmt.Sprintf(`exits = ["exit=%s"]
password = %q
tun-addr = "10.9.0.2/24"
mode = "adapter"
tun-mtu = 1380
transport = "udp"
paths = 4
tcp-insecure = true
dns = ["198.51.100.53"]
window = "none"
calibrate = false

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
rules = ["domain,full.example,direct", "suffix,blocked.example,block", "keyword,tracker,block", "cidr,198.51.100.0/24,direct"]
`, srvConn.LocalAddr(), password)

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
	t.Logf("settings: %d bytes", len(settings))
	StopTsubasa()
}

// The application writes Xray's configuration as JSON (see
// ios/App/ConfigBuilder.swift, xrayConfig). This is that JSON for a node,
// split rules and the default DNS servers, to catch a field this core version
// does not know or a rule it refuses.
func TestSwiftXrayConfigIsAccepted(t *testing.T) {
	goDir := os.Getenv("XRAY_GEO_DIR")
	if goDir == "" {
		t.Skip("XRAY_GEO_DIR is not set")
	}
	SetAssetDir(goDir)

	backend, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer backend.Close()
	backendPort := backend.Addr().(*net.TCPAddr).Port

	port, err := FreePorts(1)
	if err != nil {
		t.Fatal(err)
	}
	outbound := func(node string) string { return node }
	_ = outbound
	xrayJSON := fmt.Sprintf(`{
  "dns": {
    "disableFallbackIfMatch": true,
    "enableParallelQuery": true,
    "queryStrategy": "UseIPv4",
    "serveExpiredTTL": 3600,
    "serveStale": true,
    "servers": [
      {"address":"https://223.5.5.5/dns-query","domains":["geosite:cn"],"expectIPs":["geoip:cn"],"skipFallback":true,"tag":"dns-direct","timeoutMs":1500},
      {"address":"https://1.1.1.1/dns-query","domains":["geosite:geolocation-!cn"],"expectIPs":["geoip:!cn"],"skipFallback":true,"tag":"dns-proxy","timeoutMs":1500},
      {"address":"https://1.1.1.1/dns-query","skipFallback":false,"tag":"dns-proxy","timeoutMs":1500}
    ]
  },
  "inbounds": [
    {"listen":"127.0.0.1","port":%s,"protocol":"socks","settings":{"auth":"noauth","udp":true},
     "sniffing":{"destOverride":["http","tls","quic"],"enabled":true,"routeOnly":true},"tag":"socks-in"}
  ],
  "log": {"loglevel": "warning"},
  "outbounds": [
    {"protocol":"socks","settings":{"servers":[{"address":"127.0.0.1","port":%d}]},"tag":"proxy"},
    {"protocol":"freedom","streamSettings":{"sockopt":{"domainStrategy":"UseIPv4"}},"tag":"direct"},
    {"protocol":"dns","tag":"dns-out"},
    {"protocol":"freedom","settings":{"finalRules":[{"action":"block","delay":0}]},"tag":"block"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"outboundTag":"dns-out","port":"53","type":"field"},
      {"ip":["::/0"],"outboundTag":"block","type":"field"},
      {"domain":["full:full.example"],"outboundTag":"direct","type":"field"},
      {"domain":["domain:blocked.example"],"outboundTag":"block","type":"field"},
      {"domain":["keyword:tracker"],"outboundTag":"block","type":"field"},
      {"domain":["geosite:category-ads-all"],"outboundTag":"block","type":"field"},
      {"ip":["geoip:cn"],"outboundTag":"direct","type":"field"},
      {"ip":["198.51.100.0/24"],"outboundTag":"direct","type":"field"},
      {"domain":["geosite:cn"],"outboundTag":"direct","type":"field"}
    ]
  }
}`, port, backendPort)

	if problem := StartXray(xrayJSON); problem != "" {
		t.Fatalf("StartXray: %s", problem)
	}
	defer StopXray()
	if !XrayRunning() {
		t.Fatal("Xray is not running")
	}
	if version := XrayVersion(); !strings.Contains(version, "26.11") {
		t.Logf("xray version: %q", version)
	}
	time.Sleep(200 * time.Millisecond)
	StopXray()
	if XrayRunning() {
		t.Fatal("Xray is still running after StopXray")
	}
}

// 0.2.4 的分组：多条规则指向 [lanes] 里的 lane，每个节点自带密码。
// 这段 TOML 是 ConfigBuilder.yamabikoNodesConfig 的输出形状，用来确认核心认这些键。
func TestSwiftYamabikoLanesConfigIsAccepted(t *testing.T) {
	const password = "lanes-test-pw"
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
		Obfs: true, ObfsPrefix: "tls",
	}).Run(ctx)
	addr := srvConn.LocalAddr().String()

	config := fmt.Sprintf(`nodes = ["tsubasa://%s@%s?obfs=tls#first", "tsubasa://%s@%s?obfs=tls#second"]
active = "first"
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
g1 = "second"

[route]
ipv6 = "block"
china-direct = true
rules = ["suffix,youtube.example,g1", "suffix,netflix.example,g1", "suffix,direct.example,direct", "cidr,198.51.100.0/24,direct"]
`, password, addr, password, addr)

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
	t.Logf("settings: %d bytes", len(settings))
	StopTsubasa()
}
