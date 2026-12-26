// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package names

import (
	"encoding/binary"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"
)

// query makes a question for name; with it, tests need no resolver to write one.
func query(t testing.TB, id uint16, name string, typ uint16) []byte {
	t.Helper()
	msg, ok := buildQuery(id, name, typ, netip.Prefix{})
	if !ok {
		t.Fatalf("buildQuery(%q)", name)
	}
	return msg
}

// answerTo makes a response to q holding addrs under the question's name
// (written as a pointer to it), each with ttl: A records, and AAAA ones for
// the addresses that are IPv6.
func answerTo(t testing.TB, q []byte, ttl uint32, addrs ...string) []byte {
	t.Helper()
	out := makeAnswer(q, ttl, addrs...)
	if out == nil {
		t.Fatal("answerTo: not a query")
	}
	return out
}

// makeAnswer is answerTo for the fakes, which have no test to fail: nil when q
// is not a query.
func makeAnswer(q []byte, ttl uint32, addrs ...string) []byte {
	_, qq, ok := parseQuery(q)
	if !ok {
		return nil
	}
	out := append([]byte(nil), q[:qq.end]...)
	binary.BigEndian.PutUint16(out[2:], flagQR|flagRD|flagRA)
	binary.BigEndian.PutUint16(out[6:], uint16(len(addrs)))
	binary.BigEndian.PutUint16(out[8:], 0)
	binary.BigEndian.PutUint16(out[10:], 0)
	for _, a := range addrs {
		ip := netip.MustParseAddr(a)
		typ := uint16(typeA)
		if ip.Is6() {
			typ = typeAAAA
		}
		out = append(out, 0xC0, dnsHeader) // the question's name
		out = binary.BigEndian.AppendUint16(out, typ)
		out = binary.BigEndian.AppendUint16(out, classIN)
		out = binary.BigEndian.AppendUint32(out, ttl)
		out = binary.BigEndian.AppendUint16(out, uint16(ip.BitLen()/8))
		out = append(out, ip.AsSlice()...)
	}
	return out
}

func TestQueryRoundTrip(t *testing.T) {
	msg := query(t, 0xBEEF, "WWW.Example.COM.", typeA)
	id, q, ok := parseQuery(msg)
	if !ok || id != 0xBEEF || q.Name != "www.example.com" || q.Type != typeA || q.Class != classIN || q.end != len(msg) {
		t.Fatalf("parseQuery: ok=%v id=%#x q=%+v, message is %d bytes", ok, id, q, len(msg))
	}
	if _, _, _, _, _, ok := parseResponse(msg); ok {
		t.Fatal("a query was read as a response")
	}
	resp := answerTo(t, msg, 300, "203.0.113.7", "203.0.113.8")
	if _, _, ok := parseQuery(resp); ok {
		t.Fatal("a response was read as a query")
	}
	rid, rq, rcode, tc, addrs, ok := parseResponse(resp)
	want := []addrTTL{{netip.MustParseAddr("203.0.113.7"), 300}, {netip.MustParseAddr("203.0.113.8"), 300}}
	if !ok || rid != 0xBEEF || rq.Name != "www.example.com" || rcode != 0 || tc || !reflect.DeepEqual(addrs, want) {
		t.Fatalf("parseResponse: ok=%v id=%#x q=%+v rcode=%d tc=%v addrs=%v", ok, rid, rq, rcode, tc, addrs)
	}
}

// An answer reached through an alias lists the addresses under the alias, and
// other record types sit between them: the addresses are found all the same.
func TestResponseThroughAnAlias(t *testing.T) {
	q := query(t, 7, "www.example.com", typeA)
	out := append([]byte(nil), q...)
	binary.BigEndian.PutUint16(out[2:], flagQR|flagRA|0x0200|3) // also: truncated, and a result code
	binary.BigEndian.PutUint16(out[6:], 2)
	// www.example.com CNAME edge.example.net
	out = append(out, 0xC0, dnsHeader)
	out = binary.BigEndian.AppendUint16(out, 5)
	out = binary.BigEndian.AppendUint16(out, classIN)
	out = binary.BigEndian.AppendUint32(out, 60)
	alias := []byte("\x04edge\x07example\x03net\x00")
	out = binary.BigEndian.AppendUint16(out, uint16(len(alias)))
	aliasAt := len(out)
	out = append(out, alias...)
	// edge.example.net A 198.51.100.9
	out = append(out, 0xC0, byte(aliasAt))
	out = binary.BigEndian.AppendUint16(out, typeA)
	out = binary.BigEndian.AppendUint16(out, classIN)
	out = binary.BigEndian.AppendUint32(out, 20)
	out = binary.BigEndian.AppendUint16(out, 4)
	out = append(out, 198, 51, 100, 9)
	_, rq, rcode, tc, addrs, ok := parseResponse(out)
	if !ok || rq.Name != "www.example.com" || rcode != 3 || !tc || len(addrs) != 1 || addrs[0] != (addrTTL{netip.MustParseAddr("198.51.100.9"), 20}) {
		t.Fatalf("ok=%v q=%+v rcode=%d tc=%v addrs=%v", ok, rq, rcode, tc, addrs)
	}
}

func TestMalformedMessagesAreRefused(t *testing.T) {
	good := query(t, 1, "a.example", typeA)
	loop := append(append([]byte(nil), good[:dnsHeader]...), 0xC0, dnsHeader, 0, 1, 0, 1) // a name that points at itself
	twoQuestions := append([]byte(nil), good...)
	binary.BigEndian.PutUint16(twoQuestions[4:], 2)
	notStandard := append([]byte(nil), good...)
	notStandard[2] |= 0x28 // opcode 5
	long := append([]byte(nil), good[:dnsHeader]...)
	for i := 0; i < 5; i++ { // five labels of 63: 319 characters
		long = append(long, 63)
		long = append(long, []byte(strings.Repeat("a", 63))...)
	}
	long = append(long, 0, 0, 1, 0, 1)
	for name, msg := range map[string][]byte{
		"short":         good[:dnsHeader-1],
		"cut name":      good[:dnsHeader+3],
		"cut question":  good[:len(good)-1],
		"pointer loop":  loop,
		"two questions": twoQuestions,
		"other opcode":  notStandard,
		"name too long": long,
		"reserved label": append(append([]byte(nil), good[:dnsHeader]...),
			0x80, 'a', 0, 0, 1, 0, 1),
	} {
		if _, _, ok := parseQuery(msg); ok {
			t.Errorf("%s: read as a query", name)
		}
	}
	resp := answerTo(t, good, 1, "203.0.113.1")
	if _, _, _, _, _, ok := parseResponse(resp[:len(resp)-1]); ok {
		t.Error("a response with its last record cut short was read")
	}
	lies := append([]byte(nil), resp...)
	binary.BigEndian.PutUint16(lies[6:], 2) // claims a second answer that is not there
	if _, _, _, _, _, ok := parseResponse(lies); ok {
		t.Error("a response claiming more answers than it holds was read")
	}
}

func TestReplyCarriesTheQuestionAndNothingElse(t *testing.T) {
	msg, _ := buildQuery(0x1234, "ads.example.com", typeAAAA, netip.MustParsePrefix("101.80.0.0/24")) // with an OPT record after the question
	_, q, _ := parseQuery(msg)
	out := reply(msg, q, rcodeNXDomain)
	id, rq, rcode, _, addrs, ok := parseResponse(out)
	if !ok || id != 0x1234 || rq.Name != "ads.example.com" || rq.Type != typeAAAA || rcode != rcodeNXDomain || len(addrs) != 0 {
		t.Fatalf("ok=%v id=%#x q=%+v rcode=%d addrs=%v", ok, id, rq, rcode, addrs)
	}
	if len(out) != q.end {
		t.Fatalf("the reply is %d bytes, the header and question are %d", len(out), q.end)
	}
	flags := binary.BigEndian.Uint16(out[2:])
	if flags&flagRD == 0 || flags&flagRA == 0 {
		t.Fatalf("flags %#x: recursion desired and available must both be set", flags)
	}
	for _, off := range []int{6, 8, 10} {
		if binary.BigEndian.Uint16(out[off:]) != 0 {
			t.Fatalf("record count at %d is not zero", off)
		}
	}
}

// The probe's question names the network it asks for, as RFC 7871 lays it out.
func TestQueryWithClientSubnet(t *testing.T) {
	msg, ok := buildQuery(9, "example.com", typeA, netip.MustParsePrefix("101.80.7.9/22"))
	if !ok {
		t.Fatal("buildQuery")
	}
	_, q, ok := parseQuery(msg)
	if !ok || binary.BigEndian.Uint16(msg[10:]) != 1 {
		t.Fatalf("ok=%v, additional records %d, want 1", ok, binary.BigEndian.Uint16(msg[10:]))
	}
	opt := msg[q.end:]
	want := []byte{
		0,     // root
		0, 41, // OPT
		0x04, 0xD0, // 1232
		0, 0, 0, 0, // extended rcode, version, flags
		0, 11, // rdata: the option's code and length (4), then the option (7)
		0, 8, // client subnet
		0, 7, // option: 4 + 3 address bytes
		0, 1, // IPv4
		22, 0, // source /22, scope 0
		101, 80, 4, // the prefix, masked: 101.80.4.0/22
	}
	if !reflect.DeepEqual(opt, want) {
		t.Fatalf("OPT record\n got %v\nwant %v", opt, want)
	}
	plain, _ := buildQuery(9, "example.com", typeA, netip.Prefix{})
	if len(plain) != q.end || binary.BigEndian.Uint16(plain[10:]) != 0 {
		t.Fatalf("a query for no subnet carries %d bytes after the question", len(plain)-q.end)
	}
	for _, bad := range []string{"", "a..b", strings.Repeat("a", 64) + ".com"} {
		if _, ok := buildQuery(1, bad, typeA, netip.Prefix{}); ok {
			t.Errorf("buildQuery(%q) made a message", bad)
		}
	}
}

func FuzzParse(f *testing.F) {
	q, _ := buildQuery(1, "www.example.com", typeA, netip.MustParsePrefix("101.80.0.0/24"))
	f.Add(q)
	f.Add(append(append([]byte(nil), q[:dnsHeader]...), 0xC0, dnsHeader))
	f.Fuzz(func(t *testing.T, msg []byte) {
		if _, qq, ok := parseQuery(msg); ok {
			_ = reply(msg, qq, rcodeServFail)
		}
		_, _, _, _, _, _ = parseResponse(msg)
		if pkt, ok := buildUDP4(netip.MustParseAddrPort("10.0.0.1:53"), netip.MustParseAddrPort("10.0.0.2:5353"), msg); ok {
			if d, ok := parseUDP4(pkt); !ok || string(d.Payload) != string(msg) {
				t.Fatal("a packet built did not parse back to its payload")
			}
		}
		_, _ = parseUDP4(msg)
	})
}

func TestUDPPacketRoundTripAndChecksums(t *testing.T) {
	src, dst := netip.MustParseAddrPort("1.1.1.1:53"), netip.MustParseAddrPort("10.9.0.2:50123")
	for _, payload := range [][]byte{[]byte("odd"), []byte("even"), {}} {
		pkt, ok := buildUDP4(src, dst, payload)
		if !ok {
			t.Fatal("buildUDP4")
		}
		d, ok := parseUDP4(pkt)
		if !ok || d.Src != src || d.Dst != dst || string(d.Payload) != string(payload) {
			t.Fatalf("parsed %+v ok=%v", d, ok)
		}
		// Checked the way a receiver does: each sum, with its checksum in
		// place, comes to all ones.
		if s := fold(sum16(pkt[:20], 0)); s != 0 {
			t.Fatalf("IPv4 header checksum off by %#x", s)
		}
		udp := pkt[20:]
		if s := fold(sum16(udp, sum16(pkt[12:20], 17+uint32(len(udp))))); s != 0 {
			t.Fatalf("UDP checksum off by %#x", s)
		}
		if binary.BigEndian.Uint16(udp[6:]) == 0 {
			t.Fatal("the UDP checksum is zero, which says there is none")
		}
	}
	// Some payload's checksum comes to zero, which is sent as all ones: zero
	// in the field says there is no checksum at all.
	zeroes := 0
	for v := 0; v < 1<<16; v++ {
		pkt, _ := buildUDP4(src, dst, []byte{byte(v >> 8), byte(v)})
		switch binary.BigEndian.Uint16(pkt[26:]) {
		case 0:
			t.Fatalf("payload %#04x: a checksum field of zero", v)
		case 0xffff:
			zeroes++
		}
	}
	if zeroes == 0 {
		t.Fatal("no two-byte payload has a checksum of zero: the case is not tested")
	}
	pkt, _ := buildUDP4(src, dst, []byte("x"))
	frag := append([]byte(nil), pkt...)
	frag[6] = 0x20 // more fragments
	tcp := append([]byte(nil), pkt...)
	tcp[9] = 6
	short := append([]byte(nil), pkt...)
	binary.BigEndian.PutUint16(short[24:], 99) // a UDP length that is not the packet's
	for name, p := range map[string][]byte{"fragment": frag, "tcp": tcp, "wrong length": short, "cut": pkt[:len(pkt)-1], "empty": nil} {
		if _, ok := parseUDP4(p); ok {
			t.Errorf("%s: parsed", name)
		}
	}
	if _, ok := buildUDP4(netip.MustParseAddrPort("[::1]:53"), dst, nil); ok {
		t.Error("built an IPv4 packet from an IPv6 address")
	}
}

func TestSetContains(t *testing.T) {
	s, err := NewSet([]string{"10.0.0.0/8", "192.0.2.0/25", "192.0.2.128/25", "198.51.100.7/32", "10.1.0.0/16"})
	if err != nil {
		t.Fatal(err)
	}
	if len(s.lo) != 3 {
		t.Fatalf("%d ranges, want 3: the two halves join and the /16 is inside the /8", len(s.lo))
	}
	for addr, want := range map[string]bool{
		"9.255.255.255": false, "10.0.0.0": true, "10.255.255.255": true, "11.0.0.0": false,
		"192.0.1.255": false, "192.0.2.0": true, "192.0.2.127": true, "192.0.2.128": true, "192.0.2.255": true, "192.0.3.0": false,
		"198.51.100.6": false, "198.51.100.7": true, "198.51.100.8": false,
		"0.0.0.0": false, "255.255.255.255": false,
	} {
		if got := s.Contains(netip.MustParseAddr(addr)); got != want {
			t.Errorf("Contains(%s) = %v, want %v", addr, got, want)
		}
	}
	if s.Contains(netip.MustParseAddr("::1")) || (*Set)(nil).Contains(netip.MustParseAddr("10.0.0.1")) {
		t.Error("an IPv6 address, or anything in a nil set, was found")
	}
	all, _ := NewSet([]string{"0.0.0.0/0"})
	if !all.Contains(netip.MustParseAddr("255.255.255.255")) || !all.Contains(netip.MustParseAddr("0.0.0.0")) {
		t.Error("0.0.0.0/0 does not hold both ends")
	}
	for _, bad := range []string{"10.0.0.0", "2001:db8::/32", "x"} {
		if _, err := NewSet([]string{bad}); err == nil {
			t.Errorf("NewSet(%q) made a set", bad)
		}
	}
}

func rules(t testing.TB, dir string, lines ...string) *Rules {
	t.Helper()
	r := NewRules()
	for _, l := range lines {
		if err := r.Add(l, dir); err != nil {
			t.Fatalf("rule %q: %v", l, err)
		}
	}
	return r
}

// The most specific rule decides, in whatever order they were written.
func TestRulesMostSpecificWins(t *testing.T) {
	lines := []string{
		"suffix,example.com,direct",
		"suffix,ads.example.com,block",
		"domain,ok.ads.example.com,proxy",
		"keyword,tracker,block",
		"keyword,example,proxy", // never reached by a name a suffix rule names
		"DOMAIN-SUFFIX,cn,direct",
	}
	for _, order := range [][]int{{0, 1, 2, 3, 4, 5}, {5, 4, 3, 2, 1, 0}, {2, 0, 4, 1, 5, 3}} {
		var in []string
		for _, i := range order {
			in = append(in, lines[i])
		}
		r := rules(t, "", in...)
		if r.Len() != 6 {
			t.Fatalf("Len = %d, want 6", r.Len())
		}
		for name, want := range map[string]Verdict{
			"example.com":          Direct,
			"www.example.com":      Direct,
			"ads.example.com":      Block,
			"x.ads.example.com":    Block,
			"ok.ads.example.com":   Proxy,
			"a.ok.ads.example.com": Block, // the exact rule is for that name alone
			"WWW.Example.COM.":     Direct,
			"notexample.com":       Proxy, // not under example.com: only the keyword has it
			"mytracker.net":        Block,
			"tracker.example.com":  Direct, // a suffix rule outranks a keyword
			"www.gov.cn":           Direct,
			"cn":                   Direct,
			"cn.example.org":       Proxy, // "cn" is a suffix, not a word anywhere
			"unrelated.org":        None,
			"":                     None,
		} {
			if got, rule := r.Match(name); got != want || (want == None) != (rule == nil) {
				t.Errorf("order %v: Match(%q) = %v (rule %v), want %v", order, name, got, rule, want)
			}
		}
	}
	// keywords are tried in the order written: that is their only order
	first := rules(t, "", "keyword,goo,proxy", "keyword,google,block")
	if v, rule := first.Match("google.com"); v != Proxy || rule.Text != "keyword,goo,proxy" {
		t.Errorf("first keyword: %v by %v", v, rule)
	}
}

func TestRulesRefuseWhatTheyCannotRead(t *testing.T) {
	for _, bad := range []string{
		"suffix,example.com",           // no verdict
		"suffix,example.com,smart",     // an application's word, not a name's
		"suffix,exa mple.com,direct",   // not a name
		"suffix,,direct",               // nothing
		"domain,-,direct,extra",        // the verdict field is "direct,extra"
		"keyword,,block",               // nothing
		"keyword,two words,block",      // a space
		"geosite,cn,direct",            // no such kind
		"list,no-such-file.txt,direct", // nothing to read
	} {
		if err := NewRules().Add(bad, t.TempDir()); err == nil {
			t.Errorf("rule %q was accepted", bad)
		}
	}
	for kind, want := range map[string]bool{"domain": true, "Suffix": true, " domain-keyword ": true, "list": true, "full": true, "cidr": false, "ip-cidr": false, "": false} {
		if IsNameRule(kind) != want {
			t.Errorf("IsNameRule(%q) = %v", kind, !want)
		}
	}
	for line, ok := range map[string]bool{
		"list,somewhere/cn.txt,direct": true, // not read: it need not exist
		"list,,direct":                 false,
		"list,cn.txt,smart":            false,
		"suffix,example.com,proxy":     true,
		"suffix,exa mple.com,proxy":    false,
		"cidr,10.0.0.0/8,direct":       false, // not a rule about names
	} {
		if err := CheckRule(line); (err == nil) != ok {
			t.Errorf("CheckRule(%q) = %v", line, err)
		}
	}
	if v, ok := ParseVerdict(" REJECT "); !ok || v != Block {
		t.Errorf("reject is another word for block: got %v %v", v, ok)
	}
}

func TestListFilesInTheFormsTheyComeIn(t *testing.T) {
	dir := t.TempDir()
	write := func(name, body string) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	write("mixed.txt", "\xef\xbb\xbf# a comment\n\nexample.com\n.dotted.example\n*.star.example\n+.plus.example  # trailing\n"+
		"DOMAIN-SUFFIX,rule.example\ndomain,exact.example,DIRECT\nserver=/dnsmasq.example/114.114.114.114\n"+
		"payload:\n  - '+.yaml.example'\n  - \"quoted.example\"\n// done\n; really\nUPPER.Example\r\n"+
		// Rules of other kinds, as lists of rules carry them beside the names:
		// a keyword is kept as one, the rest are passed over and counted.
		"DOMAIN-KEYWORD,Tracker\nIP-CIDR,10.0.0.0/8,no-resolve\nIP-CIDR6,2001:db8::/32\nPROCESS-NAME,game.exe\n"+
		"  - '192.0.2.0/24'\n198.51.100.7\nip-asn,64496\nIP-CIDR,2001:db8:1::/48\n2001:db8::7\n")
	got, err := ReadList(filepath.Join(dir, "mixed.txt"))
	want := List{Names: []string{"example.com", "dotted.example", "star.example", "plus.example", "rule.example", "exact.example",
		"dnsmasq.example", "yaml.example", "quoted.example", "upper.example"}, Keywords: []string{"tracker"},
		Nets:    []netip.Prefix{netip.MustParsePrefix("10.0.0.0/8"), netip.MustParsePrefix("192.0.2.0/24"), netip.MustParsePrefix("198.51.100.7/32")},
		Skipped: 5}
	if err != nil || !reflect.DeepEqual(got, want) {
		t.Fatalf("ReadList: %v\n got %+v\nwant %+v", err, got, want)
	}

	// One line that is neither a name nor a rule fails the file, and says which.
	for _, bad := range []string{"not a name at all", "example.com,example.org", "DOMAIN-KEYWORD,two words", "server=/unfinished"} {
		write("bad.txt", "good.example\n"+bad+"\n")
		if _, err := ReadList(filepath.Join(dir, "bad.txt")); err == nil || !strings.Contains(err.Error(), "line 2") {
			t.Fatalf("a list with the line %q: %v", bad, err)
		}
	}
	// A list of nothing a rule can use is no list; one of networks alone is.
	for _, none := range []string{"# nothing\n", "IP-CIDR6,2001:db8::/32\nPROCESS-NAME,game.exe\n"} {
		write("empty.txt", none)
		if _, err := ReadList(filepath.Join(dir, "empty.txt")); err == nil {
			t.Fatalf("a list that names nothing was read: %q", none)
		}
	}
	write("nets.txt", "IP-CIDR,10.1.2.3/8\n192.0.2.0/24\n")
	if l, err := ReadList(filepath.Join(dir, "nets.txt")); err != nil || len(l.Nets) != 2 || l.Nets[0].String() != "10.0.0.0/8" {
		t.Fatalf("a list of networks: %+v %v", l, err)
	}
	write("half.txt", "server=/unfinished\n")
	if _, err := ReadList(filepath.Join(dir, "half.txt")); err == nil {
		t.Fatal("an unfinished dnsmasq line was read")
	}

	// A list's entries are suffixes; a rule written out for the same name
	// stands whichever is added first, and a longer entry still wins over a
	// shorter rule.
	write("cn.txt", "example.com\nlist-only.example\nwww.short.example\n")
	for _, order := range [][]string{
		{"list,cn.txt,direct", "suffix,example.com,proxy", "suffix,short.example,proxy"},
		{"suffix,short.example,proxy", "suffix,example.com,proxy", "list,cn.txt,direct"},
	} {
		r := rules(t, dir, order...)
		for name, want := range map[string]Verdict{
			"a.example.com":       Proxy,
			"a.list-only.example": Direct,
			"www.short.example":   Direct,
			"ftp.short.example":   Proxy,
		} {
			if got, _ := r.Match(name); got != want {
				t.Errorf("%v: Match(%q) = %v, want %v", order, name, got, want)
			}
		}
		if _, rule := r.Match("x.list-only.example"); rule == nil || !strings.Contains(rule.Text, "cn.txt") || !strings.Contains(rule.Text, "list-only.example") {
			t.Errorf("a list entry does not say which list and entry it is: %+v", rule)
		}
		if r.Len() != 4 { // example.com, list-only.example, www.short.example, short.example
			t.Errorf("%v: Len = %d, want 4", order, r.Len())
		}
		if r.direct != 2 {
			t.Errorf("%v: %d rules say direct, want 2", order, r.direct)
		}
	}

	// A list's keywords are keywords of its rule; of two lists with the same
	// name, the one written later has it.
	write("ads.txt", "DOMAIN-KEYWORD,adserv\nshared.example\n")
	write("work.txt", "shared.example\n")
	r := rules(t, dir, "list,ads.txt,block", "list,work.txt,proxy")
	if got, rule := r.Match("x.adserver.example"); got != Block || !strings.Contains(rule.Text, "ads.txt") {
		t.Errorf("a list's keyword: %v %+v", got, rule)
	}
	if got, _ := r.Match("shared.example"); got != Proxy {
		t.Errorf("the later of two lists: %v", got)
	}
	// A list's networks have its rule: the narrowest that holds an address
	// has it, the later of two lists has a network both name, and each needs
	// a route by where its rule sends it.
	write("media.txt", "IP-CIDR,203.0.113.0/24\nIP-CIDR,198.51.100.0/24\n192.0.2.0/24\n")
	write("home.txt", "203.0.113.128/25\n192.0.2.0/24\nhome.example\n")
	nr := NewRules("media")
	for _, line := range []string{"list,media.txt,media", "list,home.txt,direct", "list,ads.txt,block"} {
		if err := nr.Add(line, dir); err != nil {
			t.Fatal(err)
		}
	}
	for addr, want := range map[string]string{
		"203.0.113.5":   "media/24",
		"203.0.113.200": "direct/25",
		"192.0.2.9":     "direct/24",
		"198.51.100.1":  "media/24",
		"10.0.0.1":      "",
	} {
		got := ""
		if rule, bits := nr.Net(netip.MustParseAddr(addr)); rule != nil {
			got = rule.Verdict.String()
			if rule.Lane != "" {
				got = rule.Lane
			}
			got += "/" + strconv.Itoa(bits)
		}
		if got != want {
			t.Errorf("Net(%s) = %q, want %q", addr, got, want)
		}
	}
	outside, inside := nr.Networks()
	list := func(ps []netip.Prefix) string {
		var out []string
		for _, p := range ps {
			out = append(out, p.String())
		}
		sort.Strings(out)
		return strings.Join(out, " ")
	}
	if list(outside) != "192.0.2.0/24 203.0.113.128/25" || list(inside) != "198.51.100.0/24 203.0.113.0/24" {
		t.Errorf("networks: outside %s, inside %s", list(outside), list(inside))
	}
	if rule, _ := (*Rules)(nil).Net(netip.MustParseAddr("192.0.2.9")); rule != nil {
		t.Error("no rules have a network")
	}
	// A network two lists name is one rule: four networks, and home.example.
	if two := rules(t, dir, "list,media.txt,proxy", "list,home.txt,direct"); two.Len() != 5 {
		t.Errorf("two lists with a network in common: %d rules, want 5", two.Len())
	}

	// A list of keywords alone is a list; one whose keywords have changed is
	// other rules; a file that is not there is said.
	write("words.txt", "DOMAIN-KEYWORD,adserv\n")
	before := rules(t, dir, "list,words.txt,block")
	write("words.txt", "DOMAIN-KEYWORD,tracker\n")
	if after := rules(t, dir, "list,words.txt,block"); after.Same(before) || after.Len() != 1 {
		t.Errorf("a list of one keyword, changed: same %v, %d rules", after.Same(before), after.Len())
	}
	if err := NewRules().Add("list,nowhere.txt,block", dir); err == nil {
		t.Error("a list that is not there was read")
	}
}

// A list may be named by its address: the rule reads the copy kept of it
// under fetched/, and is a rule of no names until there is one.
func TestAListAtAnAddressIsReadFromItsCopy(t *testing.T) {
	dir := t.TempDir()
	const at = "https://lists.example.org/sets/ads.txt?v=1"
	r := rules(t, dir, "list,"+at+",block", "suffix,kept.example,direct")
	lists := r.Lists()
	if len(lists) != 1 || !lists[0].Remote || !lists[0].Missing || lists[0].Value != at {
		t.Fatalf("lists = %+v", lists)
	}
	if rel, err := filepath.Rel(filepath.Join(dir, "fetched"), lists[0].Path); err != nil || strings.ContainsAny(rel, `/\`) || !strings.HasPrefix(rel, "ads.txt-") {
		t.Fatalf("the copy is kept at %s", lists[0].Path)
	}
	if got, _ := r.Match("ads.example"); got != None {
		t.Fatalf("a list with no copy names %v", got)
	}
	// Another address, another copy, though the file is called the same.
	other := rules(t, dir, "list,https://other.example.org/ads.txt,block").Lists()[0]
	if other.Path == lists[0].Path {
		t.Fatalf("two addresses share the copy %s", other.Path)
	}

	if err := os.MkdirAll(filepath.Dir(lists[0].Path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(lists[0].Path, []byte("ads.example\nIP-CIDR,10.0.0.0/8\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	with := rules(t, dir, "list,"+at+",block", "suffix,kept.example,direct")
	if got, _ := with.Match("x.ads.example"); got != Block {
		t.Fatalf("with its copy the list names %v", got)
	}
	if l := with.Lists()[0]; l.Missing || with.Len() != 3 || l.Rule.Verdict != Block {
		t.Fatalf("lists = %+v, of %d rules", l, with.Len())
	}
	// Its networks are part of what the rules are: another, and they are others.
	if err := os.WriteFile(lists[0].Path, []byte("ads.example\nIP-CIDR,10.0.0.0/9\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if rules(t, dir, "list,"+at+",block", "suffix,kept.example,direct").Same(with) {
		t.Fatal("rules whose list has another network are taken for the same")
	}
	if with.Same(r) {
		t.Fatal("rules with a list's names and without them are taken for the same")
	}
	// A copy that cannot be read is said, as a file of the user's is.
	if err := os.WriteFile(lists[0].Path, []byte("<html>sign in</html>\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := NewRules().Add("list,"+at+",block", dir); err == nil {
		t.Fatal("a copy that is no list was read")
	}

	// Fetched in the clear, or by a scheme that is none, a list is refused,
	// by the check that reads no list as by the reading.
	for _, bad := range []string{"http://lists.example.org/ads.txt", "ftp://lists.example.org/ads.txt", "https:///ads.txt"} {
		if err := NewRules().Add("list,"+bad+",block", dir); err == nil {
			t.Errorf("Add took %q", bad)
		}
		if err := CheckRule("list," + bad + ",block"); err == nil {
			t.Errorf("CheckRule took %q", bad)
		}
	}
	if err := CheckRule("list," + at + ",block"); err != nil {
		t.Errorf("CheckRule: %v", err)
	}
}

func addrs(ttl uint32, list ...string) []addrTTL {
	var out []addrTTL
	for _, a := range list {
		out = append(out, addrTTL{netip.MustParseAddr(a), ttl})
	}
	return out
}

// 198.18.0.0/15 stands for the addresses the system sends direct (China), and
// everything else public for abroad.
func testTable(t testing.TB) *table {
	t.Helper()
	direct, err := NewSet([]string{"198.18.0.0/15"})
	if err != nil {
		t.Fatal(err)
	}
	return newTable(direct, func(a netip.Addr) bool { return a == netip.MustParseAddr("203.0.113.99") }, false)
}

func TestTableRoutesOnlyWhereNameAndAddressDisagree(t *testing.T) {
	tb := testTable(t)
	now := time.Unix(1000, 0)
	home, abroad := "198.18.0.1", "203.0.113.1"
	for _, c := range []struct {
		name    string
		verdict Verdict
		addr    string
		want    []change
	}{
		{"direct.cn", Direct, home, nil},
		{"proxy.com", Proxy, abroad, nil},
		{"direct.com", Direct, "203.0.113.2", []change{{netip.MustParseAddr("203.0.113.2"), routeDirect, routeNone}}},
		{"proxy.cn", Proxy, "198.18.0.2", []change{{netip.MustParseAddr("198.18.0.2"), routeTunnel, routeNone}}},
		{"again.proxy.cn", Proxy, "198.18.0.2", nil}, // routed already
		{"nobody.com", None, "203.0.113.3", nil},
		{"nobody.cn", None, "198.18.0.3", nil},
	} {
		if got := tb.learn(now, c.name, c.verdict, true, addrs(60, c.addr)); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s -> %s: changes %v, want %v", c.name, c.addr, got, c.want)
		}
	}
	if tn, dr := tb.routes(); tn != 1 || dr != 1 {
		t.Fatalf("routes: %d tunnel, %d direct, want one of each", tn, dr)
	}
	// Addresses nothing may route: private, loopback, link-local, carrier NAT,
	// multicast, unspecified, and the one the caller set apart.
	for _, a := range []string{"10.1.2.3", "192.168.1.1", "172.16.0.1", "127.0.0.1", "169.254.1.1", "100.64.0.1", "100.127.255.255",
		"224.0.0.1", "0.0.0.0", "255.255.255.255", "203.0.113.99"} {
		for _, v := range []Verdict{Direct, Proxy} {
			if got := tb.learn(now, "x.example", v, true, addrs(60, a)); got != nil {
				t.Errorf("%v to %s made a route: %v", v, a, got)
			}
		}
	}
	for _, a := range []string{"100.63.255.255", "100.128.0.0"} { // either side of carrier NAT
		if got := tb.learn(now, "edge.example", Direct, true, addrs(60, a)); len(got) != 1 {
			t.Errorf("%s is a public address and got no route: %v", a, got)
		}
	}
}

// Two names on one address that are to go different ways: the tunnel has it.
func TestTableTheTunnelWinsAnAddress(t *testing.T) {
	x := netip.MustParseAddr("203.0.113.5") // abroad: through the tunnel by itself
	now := time.Unix(1000, 0)

	// A name ruled direct takes it out; then a name nothing rules resolves
	// there too, and it goes back in.
	tb := testTable(t)
	if got := tb.learn(now, "direct.example", Direct, true, addrs(60, x.String())); !reflect.DeepEqual(got, []change{{x, routeDirect, routeNone}}) {
		t.Fatalf("direct first: %v", got)
	}
	if got := tb.learn(now, "other.example", None, true, addrs(60, x.String())); !reflect.DeepEqual(got, []change{{x, routeNone, routeDirect}}) {
		t.Fatalf("then a name nothing rules: %v, want the direct route taken out", got)
	}
	if tb.conflicts != 0 {
		t.Fatalf("conflicts = %d: none is counted until a direct name arrives on a held address", tb.conflicts)
	}
	// The other way round, the direct name never gets its route, and that is counted.
	tb = testTable(t)
	if got := tb.learn(now, "other.example", None, true, addrs(60, x.String())); got != nil {
		t.Fatalf("a name nothing rules, first: %v", got)
	}
	if got := tb.learn(now, "direct.example", Direct, true, addrs(60, x.String())); got != nil {
		t.Fatalf("direct second: %v, want no route", got)
	}
	if tb.conflicts != 1 {
		t.Fatalf("conflicts = %d, want 1", tb.conflicts)
	}
	// With no rule that says direct there is nothing to hold an address
	// against, and names nothing rules are not recorded at all.
	tb = testTable(t)
	tb.learn(now, "other.example", None, false, addrs(60, x.String()))
	if len(tb.entries) != 0 {
		t.Fatalf("%d addresses recorded for names that can change nothing", len(tb.entries))
	}
	// On an address that is direct by itself, a proxy name pulls it in and a
	// direct name beside it changes nothing.
	home := netip.MustParseAddr("198.18.0.9")
	tb = testTable(t)
	if got := tb.learn(now, "proxy.example", Proxy, true, addrs(60, home.String())); !reflect.DeepEqual(got, []change{{home, routeTunnel, routeNone}}) {
		t.Fatalf("proxy on a direct address: %v", got)
	}
	if got := tb.learn(now, "direct.example", Direct, true, addrs(60, home.String())); got != nil {
		t.Fatalf("a direct name beside it: %v", got)
	}
}

func TestTableLetsGoWhenAnswersRunOut(t *testing.T) {
	tb := testTable(t)
	t0 := time.Unix(1000, 0)
	a, b := netip.MustParseAddr("203.0.113.5"), netip.MustParseAddr("203.0.113.6")
	tb.learn(t0, "short.example", Direct, true, addrs(60, a.String()))  // held for the hour
	tb.learn(t0, "long.example", Direct, true, addrs(7200, b.String())) // held for its two hours
	if got := tb.sweep(t0.Add(59 * time.Minute)); got != nil {
		t.Fatalf("before the hour: %v", got)
	}
	// Seen again, its hour starts again.
	tb.learn(t0.Add(30*time.Minute), "short.example", Direct, true, addrs(60, a.String()))
	if got := tb.sweep(t0.Add(61 * time.Minute)); got != nil {
		t.Fatalf("an hour after the first sight, half an hour after the second: %v", got)
	}
	if got := tb.sweep(t0.Add(91 * time.Minute)); !reflect.DeepEqual(got, []change{{a, routeNone, routeDirect}}) {
		t.Fatalf("an hour after the last sight: %v", got)
	}
	if got := tb.sweep(t0.Add(119 * time.Minute)); got != nil {
		t.Fatalf("the long answer, before its time: %v", got)
	}
	if got := tb.sweep(t0.Add(121 * time.Minute)); !reflect.DeepEqual(got, []change{{b, routeNone, routeDirect}}) {
		t.Fatalf("the long answer, after its time: %v", got)
	}
	if len(tb.entries) != 0 {
		t.Fatalf("%d addresses still remembered", len(tb.entries))
	}
	// When the name that held an address in the tunnel runs out, the direct
	// name beside it gets its route.
	tb = testTable(t)
	tb.learn(t0, "veto.example", None, true, addrs(60, a.String()))
	tb.learn(t0.Add(30*time.Minute), "direct.example", Direct, true, addrs(60, a.String()))
	if got := tb.sweep(t0.Add(61 * time.Minute)); !reflect.DeepEqual(got, []change{{a, routeDirect, routeNone}}) {
		t.Fatalf("after the veto ran out: %v", got)
	}
}

func TestTableIsBoundedAndForgets(t *testing.T) {
	tb := testTable(t)
	tb.max = 3
	t0 := time.Unix(1000, 0)
	for i, a := range []string{"203.0.113.1", "203.0.113.2", "203.0.113.3"} {
		tb.learn(t0.Add(time.Duration(i)*time.Second), "n.example", Direct, true, addrs(60, a))
	}
	// A fourth pushes out the one seen longest ago, with its route.
	got := tb.learn(t0.Add(10*time.Second), "n.example", Direct, true, addrs(60, "203.0.113.4"))
	want := []change{{netip.MustParseAddr("203.0.113.1"), routeNone, routeDirect}, {netip.MustParseAddr("203.0.113.4"), routeDirect, routeNone}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("a fourth address: %v, want %v", got, want)
	}
	if len(tb.entries) != 3 {
		t.Fatalf("%d addresses, want 3", len(tb.entries))
	}
	out := tb.reset()
	if len(out) != 3 || len(tb.entries) != 0 {
		t.Fatalf("reset: %d routes to take out, %d addresses left", len(out), len(tb.entries))
	}
	for _, c := range out {
		if c.Route != routeNone || c.Before != routeDirect {
			t.Fatalf("reset gave %+v", c)
		}
	}
}

// A flood of answers for addresses that need no route does not push out one
// that holds a route.
func TestTableFloodsDoNotEvictRoutes(t *testing.T) {
	tb := testTable(t)
	tb.max = 64
	t0 := time.Unix(1000, 0)
	home := netip.MustParseAddr("198.18.0.1")
	if got := tb.learn(t0, "proxy.example", Proxy, true, addrs(60, home.String())); len(got) != 1 {
		t.Fatalf("the proxy route: %v", got)
	}
	for i := 0; i < 5000; i++ {
		a := netip.AddrFrom4([4]byte{203, 0, byte(i >> 8), byte(i)})
		for _, c := range tb.learn(t0.Add(time.Duration(i)*time.Millisecond), "r.example", None, true, addrs(60, a.String())) {
			if c.Addr == home {
				t.Fatalf("answer %d took out the route that was needed: %+v", i, c)
			}
		}
		if len(tb.entries) > tb.max {
			t.Fatalf("%d entries, more than %d", len(tb.entries), tb.max)
		}
	}
	if e := tb.entries[home]; e == nil || e.routed != routeTunnel {
		t.Fatalf("the proxy route is gone: %+v", e)
	}
}

// Many names on one address cost no more per answer than one.
func TestTableManyNamesOnOneAddressStayCheap(t *testing.T) {
	tb := testTable(t)
	t0 := time.Unix(1000, 0)
	a := netip.MustParseAddr("203.0.113.9")
	start := time.Now()
	for i := 0; i < 50000; i++ {
		tb.learn(t0, fmt.Sprintf("n%d.example", i), None, true, addrs(60, a.String()))
	}
	if d := time.Since(start); d > time.Second {
		t.Fatalf("50000 names on one address took %v", d)
	}
	// And they still hold it in the tunnel against a direct name.
	if got := tb.learn(t0, "direct.example", Direct, true, addrs(60, a.String())); got != nil {
		t.Fatalf("a direct route over an address held in the tunnel: %v", got)
	}
}
