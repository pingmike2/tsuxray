package yamabiko

import (
	"strings"
	"testing"

	"github.com/AFK-in-RL/tsubasa/conf"
)

// ConfigBuilder 写出来的 route.direct（LAN 段）+ suffix 直连规则能过校验。
func TestLanDirectValidates(t *testing.T) {
	cfg := `nodes = ["tsubasa://pw@1.2.3.4:15300?paths=4#n1"]
active = "n1"
password = "pw"
tun-addr = "10.9.0.2/24"
mode = "adapter"
dns = ["223.5.5.5", "119.29.29.29"]
tun-mtu = 1280
transport = "udp"
paths = 4
keepalive = "60s"
tcp-insecure = true

reorder-depth = 64
conn-window = "3M"

[fec]
enabled = true
gen = 8
target = 0.0005

[obfs]
enabled = false

[cc]
enabled = false

[streams]
tcp = true

[route]
ipv6 = "direct"
domestic = "cn"
direct = ["10.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.168.0.0/16", "198.18.0.0/15"]
split = "client"
rules = ["suffix,douyin.com,direct", "suffix,douyinvod.com,direct"]
`
	// 国内直连（domestic = "cn"）和全局代理/直连（domestic = "none"）两档
	// 都要能过校验，且 domesticOf 读回来的就是写进去的值。配置里不再有
	// 旧键 china-direct / cc.compete（ConfigBuilder 0.3.7 起不写）。
	for _, want := range []string{"cn", "none"} {
		text := strings.Replace(cfg, `domestic = "cn"`, `domestic = "`+want+`"`, 1)
		if strings.Contains(text, "china-direct") || strings.Contains(text, "compete") {
			t.Fatalf("legacy key in generated shape")
		}
		d, err := conf.Parse([]byte(text))
		if err != nil {
			t.Fatalf("domestic=%s parse: %v", want, err)
		}
		if err := validateYamabikoDoc(d); err != nil {
			t.Fatalf("domestic=%s validate: %v", want, err)
		}
		if got, err := domesticOf(d); err != nil || got != want {
			t.Fatalf("domesticOf = %q, %v; want %q", got, err, want)
		}
	}
}
