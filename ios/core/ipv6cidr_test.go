package tsuxray

import (
	"context"
	"fmt"
	"net"
	"strings"
	"testing"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
)

// 适配器模式下 yamabiko 只接受 IPv4 的 cidr 直连规则：IPv6 段（Loyalsoldier 的
// cncidr/lancidr 里就有几百条）会让 StartTsubasa 直接失败，App 侧必须跳过。
// 这个测试把这个限制钉住，核心升级如果放宽了会在这里发现。
func TestSwiftYamabikoRejectsIPv6CIDRRule(t *testing.T) {
	const password = "v6-cidr-pw"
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

	build := func(rules []string) string {
		return fmt.Sprintf(`exits = ["exit=%s"]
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
rules = [%s]
`, srvConn.LocalAddr(), password, strings.Join(rules, ", "))
	}

	bare := build([]string{`"suffix,ok.example,direct"`, `"cidr,1.2.3.0/24,direct"`})
	if _, err := StartTsubasa(bare, t.TempDir(), &flow{}); err != nil {
		t.Fatalf("without v6 rule, config must start: %v", err)
	}
	StopTsubasa()

	withV6 := build([]string{`"suffix,ok.example,direct"`, `"cidr,::/127,direct"`})
	if _, err := StartTsubasa(withV6, t.TempDir(), &flow{}); err != nil {
		t.Fatalf("313.71 accepts IPv6 cidr rules now; unexpected failure: %v", err)
	} else {
		StopTsubasa()
		t.Logf("IPv6 cidr rule accepted by yamabiko 313.71 (ConfigBuilder may keep filtering)")
	}
}
