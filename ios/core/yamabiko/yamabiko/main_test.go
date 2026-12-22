// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"testing"

	"github.com/AFK-in-RL/tsubasa/conf"
)

func TestParseExits(t *testing.T) {
	// exits + active: active must be moved first (numeric addrs avoid DNS).
	d, err := conf.Parse([]byte("exits = [\"tokyo=127.0.0.1:15300\", \"osaka=127.0.0.2:15300\"]\nactive = \"osaka\"\n"))
	if err != nil {
		t.Fatal(err)
	}
	names, addrs, err := parseExits(d)
	if err != nil {
		t.Fatal(err)
	}
	if len(names) != 2 || len(addrs) != 2 {
		t.Fatalf("got names=%v addrs=%d", names, len(addrs))
	}
	if names[0] != "osaka" {
		t.Fatalf("active 'osaka' should be first, got %v", names)
	}

	// server fallback: name = address.
	d2, _ := conf.Parse([]byte("server = \"127.0.0.1:9999\"\n"))
	n2, a2, err := parseExits(d2)
	if err != nil || len(n2) != 1 || n2[0] != "127.0.0.1:9999" || len(a2) != 1 {
		t.Fatalf("server fallback: names=%v err=%v", n2, err)
	}

	// malformed exit and no-exit cases must error.
	if _, _, err := parseExits(mustDoc(t, "exits = [\"noequals\"]\n")); err == nil {
		t.Fatal("expected error for exit without '='")
	}
	if _, _, err := parseExits(mustDoc(t, "mtu = 1400\n")); err == nil {
		t.Fatal("expected error when no exits/server configured")
	}
}

func TestParseYamabikoTransport(t *testing.T) {
	cases := []struct {
		raw  string
		want string
		ok   bool
	}{
		{"", "udp", true},
		{" UDP ", "udp", true},
		{"tcp", "tcp", true},
		{"auto", "auto", true},
		{"faketcp", "faketcp", true},
		{"faketcp-auto", "faketcp-auto", true},
		{"bogus", "", false},
	}
	for _, c := range cases {
		got, err := parseYamabikoTransport(c.raw)
		if c.ok && (err != nil || got != c.want) {
			t.Fatalf("parseYamabikoTransport(%q) = %q, %v; want %q", c.raw, got, err, c.want)
		}
		if !c.ok && err == nil {
			t.Fatalf("parseYamabikoTransport(%q) should fail", c.raw)
		}
	}
}

func TestRelayTransportForYamabiko(t *testing.T) {
	for _, c := range []struct {
		yamabiko string
		relay    string
	}{
		{"udp", "udp"},
		{"tcp", "udp"},
		{"auto", "udp"},
		{"faketcp", "faketcp"},
		{"faketcp-auto", "auto"},
	} {
		if got := relayTransportForYamabiko(c.yamabiko); got != c.relay {
			t.Fatalf("relayTransportForYamabiko(%q) = %q, want %q", c.yamabiko, got, c.relay)
		}
	}
}

func mustDoc(t *testing.T, s string) *conf.Doc {
	t.Helper()
	d, err := conf.Parse([]byte(s))
	if err != nil {
		t.Fatal(err)
	}
	return d
}
