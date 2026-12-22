// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package approute

import (
	"net/netip"
	"testing"
	"time"

	"github.com/pingmike2/tsuxray/ios/core/yamabiko/procmatch"
)

// ipv4 builds a minimal IPv4 packet with the given protocol, addresses, and a
// transport header carrying src/dst ports. ihl is the IP header length in
// bytes (20 for no options); proto is the IP protocol number.
func ipv4(ihl, proto int, src, dst string, sport, dport uint16) []byte {
	p := make([]byte, ihl+4)
	p[0] = 0x40 | byte(ihl/4) // version 4 + IHL in 32-bit words
	p[2], p[3] = byte(len(p)>>8), byte(len(p))
	p[9] = byte(proto)
	copy(p[12:16], netip.MustParseAddr(src).AsSlice())
	copy(p[16:20], netip.MustParseAddr(dst).AsSlice())
	p[ihl] = byte(sport >> 8)
	p[ihl+1] = byte(sport)
	p[ihl+2] = byte(dport >> 8)
	p[ihl+3] = byte(dport)
	return p
}

func TestParseIPv4(t *testing.T) {
	tcp := ipv4(20, 6, "192.168.1.5", "1.1.1.1", 51000, 443)
	got, ok := ParseIPv4(tcp)
	if !ok {
		t.Fatal("TCP packet: ok=false")
	}
	want := Tuple{
		Proto:   procmatch.TCP,
		SrcIP:   netip.MustParseAddr("192.168.1.5"),
		DstIP:   netip.MustParseAddr("1.1.1.1"),
		SrcPort: 51000, DstPort: 443,
	}
	if got != want {
		t.Errorf("TCP tuple = %+v, want %+v", got, want)
	}

	// UDP, with IP options (ihl=24) so the transport header is past the options.
	udp := ipv4(24, 17, "10.0.0.2", "8.8.8.8", 5353, 53)
	got, ok = ParseIPv4(udp)
	if !ok || got.Proto != procmatch.UDP || got.DstPort != 53 || got.SrcPort != 5353 {
		t.Errorf("UDP+options tuple = %+v ok=%v", got, ok)
	}
}

func TestParseIPv4Rejects(t *testing.T) {
	cases := map[string][]byte{
		"too short": make([]byte, 10),
		"icmp":      ipv4(20, 1, "10.0.0.1", "10.0.0.2", 0, 0),
		"ihl<20":    {0x44, 0, 0, 0}, // version 4, ihl=16 bytes (invalid)
		"truncated tx": func() []byte { // valid IP header but no room for ports
			p := ipv4(20, 6, "10.0.0.1", "10.0.0.2", 1, 2)
			return p[:21]
		}(),
		"fragmented": func() []byte {
			p := ipv4(20, 17, "10.0.0.1", "10.0.0.2", 1, 2)
			p[6] = 0x20 // more-fragments flag
			return p
		}(),
		"bad total length": func() []byte {
			p := ipv4(20, 17, "10.0.0.1", "10.0.0.2", 1, 2)
			p[3]--
			return p
		}(),
		"ipv6": {0x60, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
	}
	for name, pkt := range cases {
		if _, ok := ParseIPv4(pkt); ok {
			t.Errorf("%s: expected ok=false", name)
		}
	}
}

func TestPolicy(t *testing.T) {
	p := NewPolicy(
		[]string{"cs2.exe", `C:\Games\Steam\steam.exe`}, // direct (one with a path)
		[]string{"Chrome.exe"},                          // smart (mixed case)
		[]string{"firefox.exe", "cs2.exe"},              // proxy — cs2 also in direct
	)
	for _, c := range []struct {
		app        string
		wantBucket Bucket
		wantListed bool
	}{
		{"cs2.exe", Direct, true},       // conflict: direct wins over proxy
		{"steam.exe", Direct, true},     // matched despite the config path prefix
		{"chrome.exe", Smart, true},     // case-insensitive
		{"firefox.exe", Proxy, true},    // explicit proxy
		{"notlisted.exe", Proxy, false}, // unlisted -> default, not listed
		{"", Proxy, false},
	} {
		b, listed := p.Lookup(c.app)
		if b != c.wantBucket || listed != c.wantListed {
			t.Errorf("Lookup(%q) = (%v,%v), want (%v,%v)", c.app, b, listed, c.wantBucket, c.wantListed)
		}
	}
	if p.Empty() {
		t.Error("policy should not be empty")
	}
	if !NewPolicy(nil, nil, nil).Empty() {
		t.Error("empty policy should report Empty()")
	}
}

// fakeMatcher resolves ports to processes, counting Lookup calls so tests can
// assert the router caches.
type fakeMatcher struct {
	byPort map[uint16]procmatch.Process
	calls  int
}

func (f *fakeMatcher) Lookup(_ netip.Addr, port uint16, _ procmatch.Proto) (procmatch.Process, bool) {
	f.calls++
	p, ok := f.byPort[port]
	return p, ok
}
func (f *fakeMatcher) All() []procmatch.Flow { return nil }
func (f *fakeMatcher) Refresh() error        { return nil }

func TestRouterDecide(t *testing.T) {
	m := &fakeMatcher{byPort: map[uint16]procmatch.Process{
		51000: {PID: 10, Name: "chrome.exe"},
		52000: {PID: 11, Name: "cs2.exe"},
		53000: {PID: 12, Name: "unknownapp.exe"},
	}}
	pol := NewPolicy([]string{"cs2.exe"}, []string{"chrome.exe"}, nil)
	r := NewRouter(pol, m)

	chrome := Tuple{Proto: procmatch.TCP, SrcIP: netip.MustParseAddr("10.0.0.2"), SrcPort: 51000, DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443}
	if d := r.Decide(chrome); d.Bucket != Smart || d.App != "chrome.exe" || !d.Listed {
		t.Errorf("chrome decision = %+v, want smart/chrome.exe/listed", d)
	}
	cs2 := Tuple{Proto: procmatch.UDP, SrcIP: netip.MustParseAddr("10.0.0.2"), SrcPort: 52000, DstIP: netip.MustParseAddr("2.2.2.2"), DstPort: 27015}
	if d := r.Decide(cs2); d.Bucket != Direct || !d.Listed {
		t.Errorf("cs2 decision = %+v, want direct/listed", d)
	}
	// Known app, but not in any bucket -> default proxy, App set, not listed.
	other := Tuple{Proto: procmatch.TCP, SrcIP: netip.MustParseAddr("10.0.0.2"), SrcPort: 53000, DstIP: netip.MustParseAddr("3.3.3.3"), DstPort: 80}
	if d := r.Decide(other); d.Bucket != Proxy || d.App != "unknownapp.exe" || d.Listed {
		t.Errorf("other decision = %+v, want proxy/unknownapp.exe/!listed", d)
	}
	// Unknown port -> miss -> default, no app.
	miss := Tuple{Proto: procmatch.TCP, SrcIP: netip.MustParseAddr("10.0.0.2"), SrcPort: 9999, DstIP: netip.MustParseAddr("4.4.4.4"), DstPort: 80}
	if d := r.Decide(miss); d.Bucket != Proxy || d.App != "" || d.Listed {
		t.Errorf("miss decision = %+v, want proxy/empty/!listed", d)
	}

	// Caching: re-deciding the same 4 tuples must not call the matcher again.
	before := m.calls
	for _, tup := range []Tuple{chrome, cs2, other, miss} {
		r.Decide(tup)
	}
	if m.calls != before {
		t.Errorf("cache miss: matcher called %d extra times", m.calls-before)
	}
}

func TestParseIPv6(t *testing.T) {
	pkt := make([]byte, 44)
	pkt[0] = 0x60 // version 6
	pkt[6] = 6    // next header = TCP
	pkt[5] = 4    // payload length
	copy(pkt[8:24], netip.MustParseAddr("2001:db8::1").AsSlice())
	copy(pkt[24:40], netip.MustParseAddr("2606:4700::1111").AsSlice())
	pkt[40], pkt[41] = 0xC7, 0x38 // src port 51000
	pkt[42], pkt[43] = 0x01, 0xBB // dst port 443
	got, ok := ParseIP(pkt)
	if !ok {
		t.Fatal("IPv6 TCP: ok=false")
	}
	want := Tuple{
		Proto:   procmatch.TCP,
		SrcIP:   netip.MustParseAddr("2001:db8::1"),
		DstIP:   netip.MustParseAddr("2606:4700::1111"),
		SrcPort: 51000, DstPort: 443,
	}
	if got != want {
		t.Errorf("IPv6 tuple = %+v, want %+v", got, want)
	}
	// truncated v6 -> !ok
	if _, ok := ParseIP(pkt[:30]); ok {
		t.Error("truncated IPv6 should be !ok")
	}
}

func TestDestinationRules(t *testing.T) {
	p := NewPolicy(nil, nil, nil)
	p.AddDomainRule("google.com", Smart)
	p.AddDomainRule("ads.evil.com", Direct)
	p.AddCIDRRule(netip.MustParsePrefix("8.8.8.0/24"), Smart)
	p.AddCIDRRule(netip.MustParsePrefix("10.0.0.0/8"), Direct)

	for _, c := range []struct {
		host string
		want Bucket
		ok   bool
	}{
		{"google.com", Smart, true},
		{"www.google.com", Smart, true},
		{"maps.l.google.com", Smart, true},
		{"notgoogle.com", Proxy, false},
		{"ads.evil.com", Direct, true},
		{"evil.com", Proxy, false}, // parent of a rule is not itself ruled
		{"", Proxy, false},
	} {
		if b, ok := p.MatchDomain(c.host); b != c.want || ok != c.ok {
			t.Errorf("MatchDomain(%q) = (%v,%v), want (%v,%v)", c.host, b, ok, c.want, c.ok)
		}
	}
	for _, c := range []struct {
		ip   string
		want Bucket
		ok   bool
	}{
		{"8.8.8.8", Smart, true},
		{"8.8.9.1", Proxy, false},
		{"10.1.2.3", Direct, true},
		{"1.1.1.1", Proxy, false},
	} {
		if b, ok := p.MatchIP(netip.MustParseAddr(c.ip)); b != c.want || ok != c.ok {
			t.Errorf("MatchIP(%q) = (%v,%v), want (%v,%v)", c.ip, b, ok, c.want, c.ok)
		}
	}
	if p.Empty() {
		t.Error("a policy with only destination rules should not be Empty")
	}
}

func TestDecideDstRulePrecedence(t *testing.T) {
	m := &fakeMatcher{byPort: map[uint16]procmatch.Process{
		52000: {Name: "cs2.exe"},   // app-listed (direct)
		53000: {Name: "other.exe"}, // not app-listed
	}}
	pol := NewPolicy([]string{"cs2.exe"}, nil, nil)
	pol.AddCIDRRule(netip.MustParsePrefix("203.0.113.0/24"), Smart) // dst rule -> smart
	r := NewRouter(pol, m)

	mk := func(port uint16, dst string) Tuple {
		return Tuple{Proto: procmatch.TCP, SrcIP: netip.MustParseAddr("10.0.0.2"),
			SrcPort: port, DstIP: netip.MustParseAddr(dst), DstPort: 443}
	}
	// app-listed flow to a dst-ruled IP: the app rule wins.
	if d := r.Decide(mk(52000, "203.0.113.5")); d.Bucket != Direct {
		t.Errorf("app rule should win, got %v", d.Bucket)
	}
	// non-app flow to a dst-ruled IP: the destination rule applies.
	if d := r.Decide(mk(53000, "203.0.113.5")); d.Bucket != Smart {
		t.Errorf("dst rule should apply, got %v", d.Bucket)
	}
	// non-app flow to an unruled IP: default proxy.
	if d := r.Decide(mk(53000, "9.9.9.9")); d.Bucket != Proxy {
		t.Errorf("unruled should be default proxy, got %v", d.Bucket)
	}
}

func TestDecidePacket(t *testing.T) {
	m := &fakeMatcher{byPort: map[uint16]procmatch.Process{51000: {Name: "cs2.exe"}}}
	r := NewRouter(NewPolicy([]string{"cs2.exe"}, nil, nil), m)

	if d, ok := r.DecidePacket(ipv4(20, 6, "10.0.0.2", "1.1.1.1", 51000, 443)); !ok || d.Bucket != Direct {
		t.Errorf("DecidePacket(cs2) = %+v ok=%v, want direct", d, ok)
	}
	// ICMP can't be parsed -> default bucket, ok=false.
	if d, ok := r.DecidePacket(ipv4(20, 1, "10.0.0.2", "1.1.1.1", 0, 0)); ok || d.Bucket != Proxy {
		t.Errorf("DecidePacket(icmp) = %+v ok=%v, want proxy/false", d, ok)
	}
}

func TestRouterCacheEvictsLeastRecentlyUsedWithoutFlush(t *testing.T) {
	r := NewRouter(NewPolicy(nil, nil, nil), &fakeMatcher{})
	base := Tuple{
		Proto: procmatch.TCP, SrcIP: netip.MustParseAddr("10.0.0.2"),
		DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443,
	}
	for i := 0; i < maxCache; i++ {
		tuple := base
		tuple.SrcPort = uint16(i)
		r.Decide(tuple)
	}
	first := base
	r.Decide(first) // make the oldest inserted flow active again
	extra := base
	extra.DstIP = netip.MustParseAddr("8.8.8.8")
	r.Decide(extra)
	if len(r.cache) != maxCache {
		t.Fatalf("cache size = %d, want %d", len(r.cache), maxCache)
	}
	if _, ok := r.cache[first]; !ok {
		t.Fatal("recently used flow was evicted")
	}
	old := base
	old.SrcPort = 1
	if _, ok := r.cache[old]; ok {
		t.Fatal("least-recently-used flow was not evicted")
	}
}

func TestRouterExpiresIdleTupleBeforePortReuse(t *testing.T) {
	now := time.Unix(1_000_000, 0)
	m := &fakeMatcher{byPort: map[uint16]procmatch.Process{51000: {Name: "first.exe"}}}
	r := NewRouter(NewPolicy([]string{"first.exe"}, []string{"second.exe"}, nil), m)
	r.now = func() time.Time { return now }
	tuple := Tuple{Proto: procmatch.TCP, SrcIP: netip.MustParseAddr("10.0.0.2"), SrcPort: 51000,
		DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443}
	if got := r.Decide(tuple); got.Bucket != Direct {
		t.Fatalf("first decision = %v, want direct", got.Bucket)
	}
	m.byPort[51000] = procmatch.Process{Name: "second.exe"}
	now = now.Add(cacheIdle / 2)
	if got := r.Decide(tuple); got.Bucket != Direct {
		t.Fatalf("active tuple changed bucket to %v", got.Bucket)
	}
	now = now.Add(cacheIdle + time.Second)
	if got := r.Decide(tuple); got.Bucket != Smart || got.App != "second.exe" {
		t.Fatalf("idle reused tuple = %+v, want second.exe/smart", got)
	}
}

func TestRouterWithoutMatcherFallsBackSafely(t *testing.T) {
	r := NewRouter(nil, nil)
	d := r.Decide(Tuple{Proto: procmatch.TCP, SrcIP: netip.MustParseAddr("10.0.0.2"), SrcPort: 1,
		DstIP: netip.MustParseAddr("1.1.1.1"), DstPort: 443})
	if d.Bucket != Proxy || d.App != "" || d.Listed {
		t.Fatalf("nil-dependency decision = %+v, want proxy fallback", d)
	}
}
