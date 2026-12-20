package tsuxray

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// 300.04 核心（rc.3 / 300.04 服务端）的配置形状，照 ConfigBuilder 生成的一字不差。
// 连的是本机临时的 300.04 测试服务端：
//
//	tsubasa-tun -mode server -tun tsub300 -listen :30100-30107 -tcp-listen :30100 \
//	  -tun-addr 10.31.0.1/24,fd09::1/64 -gateway -fec -streams \
//	  -look quic -look-site www.bing.com:443 -password test-pw-30004
//
// 和安卓 s.sh 的「配置 300.04」是同一组参数。没起它就跳过。

const (
	v30004Addr = "127.0.0.1:30100"
	v30004PW   = "test-pw-30004"
)

func v30004Up() bool { return os.Getenv("TSX_V30004") == "1" }

func startLikeApp(t *testing.T, config string) string {
	t.Helper()
	if !v30004Up() {
		t.Skip("TSX_V30004=1 才跑：需要本机的 300.04 测试服务端")
	}
	t.Setenv("TSUBASA_PASSWORD", "")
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
	t.Cleanup(StopTsubasa)
	return settings
}

// look=quic 的节点（安卓 rc.3 / 300.04 导出的链接就是这个形状）+ 分组走 look=tls 的节点
// + hop / max-rate 顶层键：隧道要真的起来。
func TestV30004LookQuicNodeTunnelComesUp(t *testing.T) {
	config := `nodes = ["tsubasa://` + v30004PW + `@` + v30004Addr + `?look=quic&sni=www.bing.com#quic-node", "tsubasa://` + v30004PW + `@` + v30004Addr + `?look=tls&transport=tcp&sni=www.bing.com#tls-node"]
active = "quic-node"
tun-addr = "10.9.0.2/24"
hop = "10m"
max-rate = "30M"
tun-mtu = 1380
transport = "udp"
paths = 4
tcp-insecure = true

[fec]
enabled = true
target = 0.0005

[obfs]
enabled = false

[cc]
enabled = false
compete = false

[streams]
tcp = true

[lanes]
g1 = "tls-node"

[route]
ipv6 = "block"
china-direct = true
rules = ["suffix,youtube.example,g1"]
`
	out := startLikeApp(t, config)
	if !strings.Contains(out, `"address":"10.9.0.2"`) {
		t.Fatalf("settings = %s", out)
	}
	// outside 列表有几千条国内网段，不打全文
	var brief struct {
		Address string `json:"address"`
		MTU     int    `json:"mtu"`
	}
	_ = json.Unmarshal([]byte(out), &brief)
	t.Logf("look=quic + hop + max-rate: 隧道起来了, 适配器 %s mtu %d", brief.Address, brief.MTU)
}

// 隧道内 IPv6：route.ipv6 = tunnel + 双栈 tun-addr。核心必须告诉适配器用哪个 IPv6 地址，
// 扩展照它配——否则核心发出的包源地址和适配器对不上，回包被系统丢掉。
func TestV30004TunnelIPv6GivesAdapterAddress(t *testing.T) {
	config := `nodes = ["tsubasa://` + v30004PW + `@` + v30004Addr + `?look=quic&sni=www.bing.com#n"]
active = "n"
tun-addr = "10.9.0.2/24,fd09::2/64"
tun-mtu = 1380
transport = "udp"
paths = 4
tcp-insecure = true

[fec]
enabled = true
target = 0.0005

[cc]
enabled = false
compete = false

[streams]
tcp = true

[route]
ipv6 = "tunnel"
china-direct = true
`
	out := startLikeApp(t, config)
	var w struct {
		Address  string   `json:"address"`
		Address6 string   `json:"address6"`
		Prefix6  int      `json:"prefix6"`
		IPv6     bool     `json:"ipv6"`
		DNS      []string `json:"dns"`
	}
	if err := json.Unmarshal([]byte(out), &w); err != nil {
		t.Fatal(err)
	}
	t.Logf("隧道内 IPv6: ipv6=%v address6=%q prefix6=%d dns=%v", w.IPv6, w.Address6, w.Prefix6, w.DNS)
	if !w.IPv6 || w.Address6 == "" {
		t.Fatalf("核心没给适配器的 IPv6 地址，扩展会退回随便的地址: %s", out)
	}
}

// 无感切换：/switch 要认 look=tls 的节点，隧道不断。
func TestV30004SwitchToLookTLSNode(t *testing.T) {
	if !v30004Up() {
		t.Skip("TSX_V30004=1 才跑")
	}
	config := `nodes = ["tsubasa://` + v30004PW + `@` + v30004Addr + `?look=quic&sni=www.bing.com#quic-node", "tsubasa://` + v30004PW + `@` + v30004Addr + `?look=tls&transport=tcp&sni=www.bing.com#tls-node"]
active = "quic-node"
tun-addr = "10.9.0.2/24"
tun-mtu = 1380
transport = "udp"
paths = 4
tcp-insecure = true

[fec]
enabled = true
target = 0.0005

[cc]
enabled = false
compete = false

[streams]
tcp = true

[route]
ipv6 = "block"
china-direct = false
`
	startLikeApp(t, config)

	// TsubasaControl 的回答是 {"status":..,"body":"<转义后的 /status JSON>"}：
	// 嵌了一层转义，直接 strings.Contains 匹配不上，要先拆开再比。
	activeOf := func() string {
		raw := TsubasaControl("GET", "/status", "")
		var outer struct {
			Status int    `json:"status"`
			Body   string `json:"body"`
		}
		if err := json.Unmarshal([]byte(raw), &outer); err != nil || outer.Status != 200 {
			t.Fatalf("/status 没成功: %.300s", raw)
		}
		var inner struct {
			Active string `json:"active"`
		}
		if err := json.Unmarshal([]byte(outer.Body), &inner); err != nil {
			t.Fatalf("/status 的 body 不是 JSON: %.300s", outer.Body)
		}
		return inner.Active
	}
	if got := activeOf(); got != "quic-node" {
		t.Fatalf("切换前 active = %q", got)
	}

	// 和扩展 runCommand 发的一样的请求
	var switched struct {
		Status int `json:"status"`
	}
	if err := json.Unmarshal([]byte(TsubasaControl("POST", "/switch?exit=tls-node", "")), &switched); err != nil || switched.Status != 200 {
		t.Fatalf("/switch 没成功: %.300s", TsubasaControl("POST", "/switch?exit=tls-node", ""))
	}
	if got := activeOf(); got != "tls-node" {
		t.Fatalf("切换后 active 还是 %q", got)
	}
	if !TsubasaRunning() {
		t.Fatal("切换后隧道不在了：不是无感")
	}
	t.Logf("/switch 到 look=tls 节点: 成功，active quic-node -> tls-node，隧道没断")
}

// 中转链（via）没有可连的：只验证这种节点配置能过核心的解析。
func TestV30004ViaNodeConfigIsParsed(t *testing.T) {
	config := `nodes = ["tsubasa://pw-end@203.0.113.20:20000?via=relay-pw&obfs=tls#via-node"]
active = "via-node"
tun-addr = "10.9.0.2/24"
tun-mtu = 1380
transport = "udp"
paths = 4
tcp-insecure = true
`
	if _, err := DeriveTsubasaKeys(config); err != nil {
		t.Fatalf("via 节点配置被拒: %v", err)
	}
	t.Log("via (中转链) 节点配置: 核心接受")
}
