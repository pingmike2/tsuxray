// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/link"
	"github.com/AFK-in-RL/tsubasa/logs"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/sizing"
	"net/netip"
	"path/filepath"
)

type fakeControlTransport struct {
	active   atomic.Int32
	switches atomic.Int32
}

func (f *fakeControlTransport) Start(context.Context) error { return nil }
func (f *fakeControlTransport) Stats() relay.Stats          { return relay.Stats{} }
func (f *fakeControlTransport) Hops() []link.HopStatus      { return nil }
func (f *fakeControlTransport) ActiveServer() int           { return int(f.active.Load()) }
func (f *fakeControlTransport) ServerCount() int            { return 2 }
func (f *fakeControlTransport) SwitchTo(i int) error {
	f.active.Store(int32(i))
	f.switches.Add(1)
	return nil
}

func TestLocalGuard(t *testing.T) {
	h := localGuard(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) }))
	cases := []struct {
		name   string
		remote string
		hdr    map[string]string
		want   int
	}{
		{"loopback v4", "127.0.0.1:5000", nil, http.StatusOK},
		{"loopback v6", "[::1]:5000", nil, http.StatusOK},
		{"remote peer blocked", "203.0.113.7:5000", nil, http.StatusForbidden},
		{"cross-site fetch blocked", "127.0.0.1:5000", map[string]string{"Sec-Fetch-Site": "cross-site"}, http.StatusForbidden},
		{"same-origin fetch ok", "127.0.0.1:5000", map[string]string{"Sec-Fetch-Site": "same-origin"}, http.StatusOK},
		{"foreign origin blocked", "127.0.0.1:5000", map[string]string{"Origin": "http://evil.example"}, http.StatusForbidden},
		{"loopback origin ok", "127.0.0.1:5000", map[string]string{"Origin": "http://127.0.0.1:5000"}, http.StatusOK},
		{"localhost origin ok", "127.0.0.1:5000", map[string]string{"Origin": "http://localhost:5000"}, http.StatusOK},
		{"uppercase localhost origin ok", "127.0.0.1:5000", map[string]string{"Origin": "https://LOCALHOST:5000"}, http.StatusOK},
		{"non-http loopback origin blocked", "127.0.0.1:5000", map[string]string{"Origin": "file://localhost"}, http.StatusForbidden},
		{"userinfo origin blocked", "127.0.0.1:5000", map[string]string{"Origin": "http://evil.example@localhost"}, http.StatusForbidden},
	}
	for _, c := range cases {
		req := httptest.NewRequest("POST", "/switch?exit=x", nil)
		req.Host = "127.0.0.1:9301"
		req.RemoteAddr = c.remote
		for k, v := range c.hdr {
			req.Header.Set(k, v)
		}
		rr := httptest.NewRecorder()
		h.ServeHTTP(rr, req)
		if rr.Code != c.want {
			t.Errorf("%s: got %d, want %d", c.name, rr.Code, c.want)
		}
	}
}

func TestLocalGuardRejectsReboundHost(t *testing.T) {
	h := localGuard(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) }))
	for _, host := range []string{"evil.example:9301", "localhost.evil.example", "192.0.2.1:9301", ""} {
		req := httptest.NewRequest(http.MethodGet, "/config", nil)
		req.RemoteAddr = "127.0.0.1:5000"
		req.Host = host
		req.Header.Set("Sec-Fetch-Site", "same-origin")
		rr := httptest.NewRecorder()
		h.ServeHTTP(rr, req)
		if rr.Code != http.StatusForbidden {
			t.Errorf("Host %q: status = %d, want 403", host, rr.Code)
		}
	}
	for _, host := range []string{"localhost:9301", "LOCALHOST:9301", "127.0.0.1:9301", "[::1]:9301"} {
		req := httptest.NewRequest(http.MethodGet, "/status", nil)
		req.RemoteAddr = "127.0.0.1:5000"
		req.Host = host
		rr := httptest.NewRecorder()
		h.ServeHTTP(rr, req)
		if rr.Code != http.StatusOK {
			t.Errorf("Host %q: status = %d, want 200", host, rr.Code)
		}
	}
}

func TestControlReadEndpointRequiresGET(t *testing.T) {
	addr := freeTCPAddr(t)
	stop, _, err := runControl(addr, &fakeControlTransport{}, []string{"a"}, "", nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()

	req, err := http.NewRequest(http.MethodPost, "http://"+addr+"/status", nil)
	if err != nil {
		t.Fatal(err)
	}
	resp, err := (&http.Client{Timeout: time.Second}).Do(req)
	if err != nil {
		t.Fatal(err)
	}
	drain(resp.Body)
	if resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST /status status = %d, want 405", resp.StatusCode)
	}
	if got := resp.Header.Get("Allow"); got != http.MethodGet {
		t.Fatalf("Allow = %q, want GET", got)
	}
	unknown, err := (&http.Client{Timeout: time.Second}).Get("http://" + addr + "/not-an-endpoint")
	if err != nil {
		t.Fatal(err)
	}
	drain(unknown.Body)
	if unknown.StatusCode != http.StatusNotFound {
		t.Fatalf("unknown endpoint status = %d, want 404", unknown.StatusCode)
	}
}

func TestControlSwitchRequiresPOST(t *testing.T) {
	addr := freeTCPAddr(t)
	tr := &fakeControlTransport{}
	stop, _, err := runControl(addr, tr, []string{"a", "b"}, "", nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()

	client := &http.Client{Timeout: time.Second}
	getResp, err := client.Get("http://" + addr + "/switch?exit=b")
	if err != nil {
		t.Fatal(err)
	}
	drain(getResp.Body)
	if getResp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("GET /switch status = %d, want 405", getResp.StatusCode)
	}
	if got := tr.switches.Load(); got != 0 {
		t.Fatalf("GET /switch called SwitchTo %d times", got)
	}

	req, err := http.NewRequest(http.MethodPost, "http://"+addr+"/switch?exit=b", nil)
	if err != nil {
		t.Fatal(err)
	}
	postResp, err := client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	drain(postResp.Body)
	if postResp.StatusCode != http.StatusOK {
		t.Fatalf("POST /switch status = %d, want 200", postResp.StatusCode)
	}
	if got := tr.ActiveServer(); got != 1 {
		t.Fatalf("active server = %d, want 1", got)
	}
}

// An upload's streams go by several paths, of which the packets' is one: the panel shows
// each that something went on lately as in use.
func TestAPathThatStreamsGoByIsShownInUse(t *testing.T) {
	const never = -1
	for i, e := range pathsJSON([]link.PathStat{
		{Active: true, DataOut: never, DataIn: never},
		{DataOut: time.Second, DataIn: never},
		{DataOut: 5 * time.Second, DataIn: never},
		{DataOut: never, DataIn: never},
	}) {
		if want := i < 2; e["active"] != want {
			t.Errorf("path %d is shown active: %v, want %v", i, e["active"], want)
		}
	}
}

func TestReadLimitedRejectsOversize(t *testing.T) {
	if _, err := readLimited(strings.NewReader("12345"), 4); err == nil {
		t.Fatal("expected oversize error")
	}
	b, err := readLimited(strings.NewReader("1234"), 4)
	if err != nil {
		t.Fatal(err)
	}
	if string(b) != "1234" {
		t.Fatalf("body = %q, want 1234", b)
	}
}

// A node under TCP headers with a look is not asked: over UDP it would be asked under another.
func TestControlNodesLeavesFakeTCPUnderALookUnprobed(t *testing.T) {
	dir := t.TempDir()
	cfgPath := dir + string(os.PathSeparator) + "yamabiko.toml"
	if err := os.WriteFile(cfgPath, []byte(`nodes = ["tsubasa://pw@127.0.0.1:9?transport=faketcp&look=tls&sni=www.example.com#Fake"]`), 0o600); err != nil {
		t.Fatal(err)
	}
	addr := freeTCPAddr(t)
	stop, _, err := runControl(addr, &fakeControlTransport{}, []string{"a"}, cfgPath, nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()

	resp, err := (&http.Client{Timeout: time.Second}).Get("http://" + addr + "/nodes")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /nodes status = %d, want 200", resp.StatusCode)
	}
	var nodes []nodeStat
	if err := json.NewDecoder(resp.Body).Decode(&nodes); err != nil {
		t.Fatal(err)
	}
	if len(nodes) != 1 || nodes[0].Name != "Fake" || nodes[0].Transport != "faketcp" {
		t.Fatalf("nodes = %+v", nodes)
	}
	if nodes[0].OK || nodes[0].RTTms != 0 {
		t.Fatalf("the node was asked: %+v", nodes[0])
	}
}

// (Of the two the second goes under TCP headers, and is asked over UDP.)
func TestControlNodesUsesGlobalPassword(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	wire, err := relay.ListenUDP("127.0.0.1:0", false)
	if err != nil {
		t.Fatal(err)
	}
	defer wire.Close()
	upstream, err := net.ResolveUDPAddr("udp", "127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	cfg := relay.Config{
		PSK: crypto.DerivePSK("global-probe-password"),
		Win: sizing.Window{Lo: 312, Hi: 532}, MaxWire: 1452, Policy: sizing.Auto,
	}
	go relay.NewServer(wire, upstream, cfg).Run(ctx)

	cfgPath := t.TempDir() + string(os.PathSeparator) + "yamabiko.toml"
	contents := "password = \"global-probe-password\"\n" +
		"nodes = [\"tsubasa://" + wire.LocalAddr().String() + "#Global\", \"tsubasa://" + wire.LocalAddr().String() + "?transport=faketcp#Under\"]\n"
	if err := os.WriteFile(cfgPath, []byte(contents), 0o600); err != nil {
		t.Fatal(err)
	}
	addr := freeTCPAddr(t)
	stop, _, err := runControl(addr, &fakeControlTransport{}, []string{"a"}, cfgPath, nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()
	resp, err := (&http.Client{Timeout: 3 * time.Second}).Get("http://" + addr + "/nodes")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var nodes []nodeStat
	if err := json.NewDecoder(resp.Body).Decode(&nodes); err != nil {
		t.Fatal(err)
	}
	if len(nodes) != 2 || !nodes[0].OK || !nodes[1].OK {
		t.Fatalf("global-password probe = %+v", nodes)
	}
}

// One packet that a path held up is not how far an exit is.
func TestControlNodesSaysTheLeastOfThree(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	server, err := relay.ListenUDP("127.0.0.1:0", false)
	if err != nil {
		t.Fatal(err)
	}
	defer server.Close()
	go relay.NewServer(server, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 9}, relay.Config{PSK: crypto.DerivePSK("pw"), MaxWire: 1452, Policy: sizing.Auto}).Run(t.Context())
	front, err := net.ListenUDP("udp", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer front.Close()
	var asked atomic.Int32
	go func() { // the path: every other one that asks has its answers held up
		to := map[netip.AddrPort]net.Conn{}
		for b := make([]byte, 2048); ; {
			n, from, err := front.ReadFromUDPAddrPort(b)
			if err != nil {
				return
			}
			c := to[from]
			if c == nil {
				if c, err = net.Dial("udp", server.LocalAddr().String()); err != nil {
					return
				}
				defer c.Close()
				to[from] = c
				held := time.Duration(asked.Add(1)%2) * 300 * time.Millisecond
				go func() {
					for b := make([]byte, 2048); ; {
						n, err := c.Read(b)
						if err != nil {
							return
						}
						time.Sleep(held)
						_, _ = front.WriteToUDPAddrPort(b[:n], from)
					}
				}()
			}
			_, _ = c.Write(b[:n])
		}
	}()
	cfgPath := filepath.Join(t.TempDir(), "yamabiko.toml")
	if err := os.WriteFile(cfgPath, []byte("nodes = [\"tsubasa://pw@"+front.LocalAddr().String()+"#Far\"]\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	w, r := httptest.NewRecorder(), httptest.NewRequest("GET", "http://127.0.0.1/nodes", nil)
	r.RemoteAddr = "127.0.0.1:1"
	newControl(&fakeControlTransport{}, []string{"a"}, cfgPath, nil, nil, nil, nil).ServeHTTP(w, r)
	var nodes []nodeStat
	if err := json.Unmarshal(w.Body.Bytes(), &nodes); err != nil || len(nodes) != 1 || !nodes[0].OK || nodes[0].RTTms >= 250 || asked.Load() != 3 {
		t.Fatalf("%s, asked %d times: %v", w.Body, asked.Load(), err)
	}
}

func freeTCPAddr(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := ln.Addr().String()
	if err := ln.Close(); err != nil {
		t.Fatal(err)
	}
	return addr
}

func drain(rc io.ReadCloser) {
	_, _ = io.Copy(io.Discard, rc)
	_ = rc.Close()
}

// Exits configured the plain way -- `exits`, or a single `server` -- are checked
// like nodes are, with the file's own password and settings: the panel's service
// board is drawn from this, and most configurations have no node links at all.
func TestControlNodesChecksPlainExits(t *testing.T) {
	t.Setenv("TSUBASA_PASSWORD", "")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	wire, err := relay.ListenUDP("127.0.0.1:0", false)
	if err != nil {
		t.Fatal(err)
	}
	defer wire.Close()
	upstream, err := net.ResolveUDPAddr("udp", "127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	cfg := relay.Config{
		PSK: crypto.DerivePSK("plain-exit-password"),
		Win: sizing.Window{Lo: 312, Hi: 532}, MaxWire: 1452, Policy: sizing.Auto,
	}
	go relay.NewServer(wire, upstream, cfg).Run(ctx)
	// A port nothing listens on: an exit that does not answer.
	dead, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	deadAddr := dead.LocalAddr().String()
	dead.Close()

	check := func(contents string) []nodeStat {
		t.Helper()
		cfgPath := t.TempDir() + string(os.PathSeparator) + "yamabiko.toml"
		if err := os.WriteFile(cfgPath, []byte("password = \"plain-exit-password\"\n"+contents), 0o600); err != nil {
			t.Fatal(err)
		}
		addr := freeTCPAddr(t)
		stop, _, err := runControl(addr, &fakeControlTransport{}, []string{"a"}, cfgPath, nil, nil, nil, nil)
		if err != nil {
			t.Fatal(err)
		}
		defer stop()
		resp, err := (&http.Client{Timeout: 8 * time.Second}).Get("http://" + addr + "/nodes")
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			t.Fatalf("GET /nodes status = %d", resp.StatusCode)
		}
		var nodes []nodeStat
		if err := json.NewDecoder(resp.Body).Decode(&nodes); err != nil {
			t.Fatal(err)
		}
		return nodes
	}

	nodes := check("exits = [\"near=" + wire.LocalAddr().String() + "\", \"gone=" + deadAddr + "\"]\n")
	if len(nodes) != 2 {
		t.Fatalf("two exits, %d answers: %+v", len(nodes), nodes)
	}
	if nodes[0].Name != "near" || nodes[0].Server != wire.LocalAddr().String() || !nodes[0].OK {
		t.Fatalf("the exit that answers: %+v", nodes[0])
	}
	if nodes[1].Name != "gone" || nodes[1].OK {
		t.Fatalf("the exit that does not: %+v", nodes[1])
	}

	nodes = check("server = \"" + wire.LocalAddr().String() + "\"\n")
	if len(nodes) != 1 || nodes[0].Name != wire.LocalAddr().String() || !nodes[0].OK {
		t.Fatalf("a single server, named by its address: %+v", nodes)
	}

	// A node through a chain of relays (via=) is checked as the client goes:
	// the first relay under the chain's key, the server at the end under its
	// own, through the chain. One whose server does not take its key is not.
	chain := relay.Config{PSK: pskFor("the chain's password"), Win: sizing.Window{}, MaxWire: 1452, Policy: sizing.Auto}
	last, err := relay.ListenUDP("127.0.0.1:0", false)
	if err != nil {
		t.Fatal(err)
	}
	defer last.Close()
	carrier, carried := relay.NewCarrier(last, chain)
	go carrier.Run(ctx)
	far := cfg
	far.MaxWire, _ = relay.CarriedSizes(0)
	go relay.NewServer(carried, upstream, far).Run(ctx)
	mid, err := relay.ListenUDP("127.0.0.1:0", false)
	if err != nil {
		t.Fatal(err)
	}
	defer mid.Close()
	go relay.NewMiddle(mid, last.LocalAddr().(*net.UDPAddr), chain, chain).Run(ctx)
	viaNode := func(password, name string) string {
		return "tsubasa://" + password + "@" + mid.LocalAddr().String() + "?via=" + url.QueryEscape("the chain's password") + "#" + name
	}
	nodes = check("nodes = [\"" + viaNode("plain-exit-password", "far") + "\", \"" + viaNode("not-the-far-password", "stranger") + "\"]\n")
	if len(nodes) != 2 || nodes[0].Name != "far" || !nodes[0].OK || nodes[0].Server != mid.LocalAddr().String() {
		t.Fatalf("a node through a chain: %+v", nodes)
	}
	if nodes[1].Name != "stranger" || nodes[1].OK {
		t.Fatalf("a node through a chain whose server does not take its key: %+v", nodes[1])
	}
}

func TestControlLogs(t *testing.T) {
	addr := freeTCPAddr(t)
	stop, _, err := runControl(addr, &fakeControlTransport{}, []string{"a"}, "", nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop()
	_, before := coreLog.After(0)
	fmt.Fprintf(coreLog, "first of the test\nsecond of the test\n")
	get := func(q string) (int, struct {
		Last  uint64      `json:"last"`
		Lines []logs.Line `json:"lines"`
	}) {
		var out struct {
			Last  uint64      `json:"last"`
			Lines []logs.Line `json:"lines"`
		}
		resp, err := (&http.Client{Timeout: time.Second}).Get("http://" + addr + "/logs" + q)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		if resp.StatusCode == http.StatusOK {
			if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
				t.Fatal(err)
			}
		}
		return resp.StatusCode, out
	}
	code, got := get(fmt.Sprintf("?after=%d", before))
	if code != http.StatusOK || got.Last != before+2 || len(got.Lines) != 2 ||
		got.Lines[0].Text != "first of the test" || got.Lines[1] != (logs.Line{N: before + 2, Text: "second of the test"}) {
		t.Fatalf("GET /logs after %d: %d %+v", before, code, got)
	}
	if code, got := get(fmt.Sprintf("?after=%d", before+1)); code != http.StatusOK || len(got.Lines) != 1 {
		t.Fatalf("reading on from the first: %d %+v", code, got)
	}
	if code, got := get(""); code != http.StatusOK || uint64(len(got.Lines)) < 2 {
		t.Fatalf("GET /logs with no number: %d, %d lines", code, len(got.Lines))
	}
	if code, _ := get("?after=soon"); code != http.StatusBadRequest {
		t.Fatalf("a number that is not one: %d, want 400", code)
	}
	resp, err := (&http.Client{Timeout: time.Second}).Post("http://"+addr+"/logs", "text/plain", nil)
	if err != nil {
		t.Fatal(err)
	}
	drain(resp.Body)
	if resp.StatusCode != http.StatusMethodNotAllowed {
		t.Fatalf("POST /logs: %d, want 405", resp.StatusCode)
	}
}

func TestControlQuit(t *testing.T) {
	post := func(addr, method string) int {
		req, err := http.NewRequest(method, "http://"+addr+"/quit", nil)
		if err != nil {
			t.Fatal(err)
		}
		resp, err := (&http.Client{Timeout: time.Second}).Do(req)
		if err != nil {
			t.Fatal(err)
		}
		drain(resp.Body)
		return resp.StatusCode
	}
	addr := freeTCPAddr(t)
	asked := make(chan struct{}, 4)
	stop, _, err := runControl(addr, &fakeControlTransport{}, []string{"a"}, "", nil, nil, nil, func() { asked <- struct{}{} })
	if err != nil {
		t.Fatal(err)
	}
	defer stop()
	// Reading the address must not stop anything.
	if code := post(addr, http.MethodGet); code != http.StatusMethodNotAllowed {
		t.Fatalf("GET /quit: %d, want 405", code)
	}
	select {
	case <-asked:
		t.Fatal("a GET stopped yamabiko")
	case <-time.After(100 * time.Millisecond):
	}
	if code := post(addr, http.MethodPost); code != http.StatusOK {
		t.Fatalf("POST /quit: %d, want 200", code)
	}
	select {
	case <-asked:
	case <-time.After(2 * time.Second):
		t.Fatal("POST /quit did not ask yamabiko to stop")
	}
	// Asked again while it is stopping: answered, and not asked twice.
	if code := post(addr, http.MethodPost); code != http.StatusOK {
		t.Fatalf("a second POST /quit: %d, want 200", code)
	}
	select {
	case <-asked:
		t.Fatal("yamabiko was asked to stop twice")
	case <-time.After(150 * time.Millisecond):
	}

	// With nothing to stop it by, it says so.
	addr2 := freeTCPAddr(t)
	stop2, _, err := runControl(addr2, &fakeControlTransport{}, []string{"a"}, "", nil, nil, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer stop2()
	if code := post(addr2, http.MethodPost); code != http.StatusNotImplemented {
		t.Fatalf("POST /quit with no way to stop: %d, want 501", code)
	}
}

// A log that cannot be written to stderr is still written to the ring.
func TestTheLogReachesTheRingWithoutAStderr(t *testing.T) {
	_, before := coreLog.After(0)
	l := log.New(logOutput(nil, failingWriter{}), "", 0)
	l.Print("without a stderr, one")
	l.Print("without a stderr, two")
	lines, _ := coreLog.After(before)
	if len(lines) != 2 || lines[1].Text != "without a stderr, two" {
		t.Fatalf("the ring got %v", lines)
	}
}

type failingWriter struct{}

func (failingWriter) Write([]byte) (int, error) { return 0, errors.New("the handle is invalid") }
