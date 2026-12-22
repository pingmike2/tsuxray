package tsuxray

import (
	"os"
	"strings"
	"testing"
)

// 测速要对三种节点都准。look 节点：只从 look 的握手开会话，探测必须带 look，
// 否则服务端不理，节点被测成"超时"。
func TestProbeLookQuicAndLegacyNodes(t *testing.T) {
	legacyPW := os.Getenv("TSX_E2E_PASSWORD")
	if legacyPW == "" {
		t.Skip("TSX_E2E_PASSWORD not set")
	}
	nodes := `[` +
		`{"name":"legacy-rc2.5","server":"127.0.0.1:20000","password":"` + legacyPW + `","transport":"udp","obfs":true},` +
		`{"name":"dead","server":"127.0.0.1:39999","password":"x","transport":"udp","obfs":true}`
	if v30004Up() {
		nodes += `,{"name":"look-quic","server":"` + v30004Addr + `","password":"` + v30004PW + `","transport":"udp","obfs":false,"look":"quic","sni":"www.bing.com"},` +
			`{"name":"look-tls","server":"` + v30004Addr + `","password":"` + v30004PW + `","transport":"tcp","obfs":false,"look":"tls","sni":"www.bing.com"}`
	}
	nodes += `]`
	out := TsubasaProbe(nodes)
	t.Logf("%s", out)
	// rc.2.5 老节点必须通（升级核心不能把它弄坏）
	if !strings.Contains(out, `"name":"legacy-rc2.5","ok":true`) {
		t.Fatalf("rc.2.5 老节点没测通: %s", out)
	}
	// 不存在的节点必须不通（不能把超时报成成功）
	if !strings.Contains(out, `"name":"dead","ok":false`) {
		t.Fatalf("死节点被测成通: %s", out)
	}
	if v30004Up() {
		if !strings.Contains(out, `"name":"look-quic","ok":true`) {
			t.Fatalf("look=quic 节点没测通（探测没带 look？）: %s", out)
		}
		if !strings.Contains(out, `"name":"look-tls","ok":true`) {
			t.Fatalf("look=tls 节点没测通: %s", out)
		}
	}
}
