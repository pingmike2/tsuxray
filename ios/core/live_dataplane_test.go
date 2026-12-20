package tsuxray

import (
	"encoding/binary"
	"os"
	"testing"
	"time"
)

func ipChecksum(b []byte) uint16 {
	var sum uint32
	for i := 0; i+1 < len(b); i += 2 {
		sum += uint32(b[i])<<8 | uint32(b[i+1])
	}
	if len(b)%2 == 1 {
		sum += uint32(b[len(b)-1]) << 8
	}
	for sum>>16 != 0 {
		sum = (sum & 0xffff) + (sum >> 16)
	}
	return ^uint16(sum)
}

// 数据面：起隧道（适配器模式），往里塞一个 DNS 查询包，看核心有没有回包。
func TestLiveDataPlane(t *testing.T) {
	pw := os.Getenv("LIVE_PW")
	if pw == "" {
		t.Skip("LIVE_PW not set")
	}
	config := `nodes = ["tsubasa://` + pw + `@64.181.251.175:20000?look=quic&sni=www.bing.com#tsubasa"]
active = "tsubasa"
tun-addr = "10.9.0.2/24"
hop = "10m"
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

[route]
ipv6 = "block"
china-direct = true
`
	keys, err := DeriveTsubasaKeys(config)
	if err != nil {
		t.Fatal(err)
	}
	_ = PrimeTsubasaKeys(keys)
	f := &flow{}
	if _, err := StartTsubasa(config, t.TempDir(), f); err != nil {
		t.Fatalf("起隧道失败: %v", err)
	}
	defer StopTsubasa()

	// 一个发往 1.1.1.1:53 的 A 查询 example.com
	dns := []byte{0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0,
		7, 'e', 'x', 'a', 'm', 'p', 'l', 'e', 3, 'c', 'o', 'm', 0, 0, 1, 0, 1}
	udp := make([]byte, 8+len(dns))
	binary.BigEndian.PutUint16(udp[0:], 50000)
	binary.BigEndian.PutUint16(udp[2:], 53)
	binary.BigEndian.PutUint16(udp[4:], uint16(len(udp)))
	copy(udp[8:], dns)
	ip := make([]byte, 20+len(udp))
	ip[0] = 0x45
	binary.BigEndian.PutUint16(ip[2:], uint16(len(ip)))
	binary.BigEndian.PutUint16(ip[4:], 1234)
	ip[8] = 64
	ip[9] = 17
	copy(ip[12:], []byte{10, 9, 0, 2})
	copy(ip[16:], []byte{1, 1, 1, 1})
	binary.BigEndian.PutUint16(ip[10:], ipChecksum(ip[:20]))
	copy(ip[20:], udp)

	InputTsubasaPacket(ip)
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		if f.count() > 0 {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	t.Logf("回包 %d 个", f.count())
	f.mu.Lock()
	if len(f.given) > 0 {
		p := f.given[0]
		t.Logf("首个回包 %d 字节, 目的地址 %d.%d.%d.%d", len(p), p[16], p[17], p[18], p[19])
	}
	f.mu.Unlock()
	if f.count() == 0 {
		t.Errorf("隧道起来了但数据面没有回包")
	}
}
