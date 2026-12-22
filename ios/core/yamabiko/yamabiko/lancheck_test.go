package yamabiko

import (
	"testing"

	"github.com/AFK-in-RL/tsubasa/conf"
)

// ConfigBuilder 写出来的 route.direct（LAN 段）+ suffix 直连规则能过校验。
func TestLanDirectValidates(t *testing.T) {
	cfg := `nodes = ["tsubasa://pw@1.2.3.4:15300?paths=4#n1"]
active = "n1"
password = "pw"
tun-addr = "10.9.0.2/24"
tun-mtu = 1380
transport = "udp"
paths = 4
tcp-insecure = true

[fec]
enabled = true
target = 0.001

[obfs]
enabled = false

[cc]
enabled = false
compete = false

[streams]
tcp = true

[route]
ipv6 = "block"
china-direct = true
direct = ["10.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16", "172.16.0.0/12", "192.0.0.0/24", "192.168.0.0/16", "198.18.0.0/15"]
split = "client"
rules = ["suffix,douyin.com,direct", "suffix,douyinvod.com,direct"]
`
	d, err := conf.Parse([]byte(cfg))
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if err := validateYamabikoDoc(d); err != nil {
		t.Fatalf("validate: %v", err)
	}
}
