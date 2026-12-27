// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/tsubasa/mesh"
	"github.com/AFK-in-RL/tsubasa/relay"
)

// adapterless is what newMeshNode is given of an adapter that is not there.
var adapterless = relay.Adapter{Addr: netip.MustParseAddr("10.9.0.2"), MTU: 1380, Write: func([]byte) error { return nil }}

// aNetwork puts one of the machines that certs are of, in the order they came, into the
// directories of those that have one.
func aNetwork(t *testing.T, dirs map[string]mesh.Dir, certs ...mesh.Cert) mesh.Owner {
	t.Helper()
	owner := mesh.NewOwner()
	var all [][]byte
	for i, c := range certs {
		dir, ok := dirs[c.Name]
		if !ok {
			dir = mesh.Dir(t.TempDir())
		}
		k, err := dir.Key()
		if err != nil {
			t.Fatal(err)
		}
		if c.Rank, c.Serial, c.Key = uint32(i+1), 1, k.Public(); c.At == nil {
			c.At = []netip.AddrPort{netip.MustParseAddrPort("127.0.0.1:9")}
		}
		raw, err := owner.Sign(c)
		if err != nil {
			t.Fatal(err)
		}
		all = append(all, raw)
	}
	for _, dir := range dirs {
		k, err := dir.Key()
		if err != nil {
			t.Fatal(err)
		}
		m, err := mesh.New(owner.Net(), k, all...)
		if err == nil {
			err = dir.Keep(m)
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	return owner
}

// panelled is a machine's node as the panel has it.
type panelled struct {
	t     *testing.T
	cfg   string
	asked *atomic.Bool // whether the system asks it for the names
	*meshNode
}

func newPanelled(t *testing.T, exits string) panelled {
	cfg := filepath.Join(t.TempDir(), "yamabiko.toml")
	if err := os.WriteFile(cfg, []byte(exits+"\ntun-addr = \"10.9.0.2/24\"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	return runPanelled(t, cfg, false)
}

// runPanelled is one with this configuration, that looks for the others in the table or not.
func runPanelled(t *testing.T, cfg string, finds bool) panelled {
	doc, err := conf.ParseFile(cfg)
	if err != nil {
		t.Fatal(err)
	}
	n := newMeshNode(t.Context(), doc, cfg, "none", adapterless, relay.Config{MaxWire: 1452})
	n.routes = func([]netip.Prefix, bool) error { return nil }
	n.finds = finds
	asked := new(atomic.Bool)
	n.names = func(on bool) error { asked.Store(on); return nil }
	n.start()
	t.Cleanup(func() { n.stop(); theNode.Store(nil) })
	return panelled{t, cfg, asked, n}
}

// asks waits for the system to ask p for the names, or to do so no longer.
func (p panelled) asks(want bool) {
	p.t.Helper()
	for end := time.Now().Add(5 * time.Second); p.asked.Load() != want; time.Sleep(5 * time.Millisecond) {
		if time.Now().After(end) {
			p.t.Fatalf("the system asks it for the names: %v", !want)
		}
	}
}

// ask is what the panel is answered.
func (p panelled) ask(path, body string, want int) (out struct {
	Key, Line string
	With      []string
}) {
	p.t.Helper()
	p.answer("POST", path, body, want, &out)
	return out
}

func (p panelled) answer(method, path, body string, want int, to any) {
	p.t.Helper()
	theNode.Store(p.meshNode)
	mux := http.NewServeMux()
	meshHandlers(mux, new(sync.Mutex))
	w := httptest.NewRecorder()
	mux.ServeHTTP(w, httptest.NewRequest(method, path, strings.NewReader(body)))
	if w.Code != want {
		p.t.Fatalf("%s %s %s: %d, want %d: %s", method, path, body, w.Code, want, w.Body)
	}
	if want == http.StatusOK {
		if err := json.Unmarshal(w.Body.Bytes(), to); err != nil {
			p.t.Fatalf("%s %s: %v: %s", method, path, err, w.Body)
		}
	}
}

type seen struct {
	State, Error string
	Nodes        []struct{ ID, Name, Can, Inside string }
	Invitations  []struct{ Can string }
}

func (p panelled) sees() (out seen) {
	p.t.Helper()
	p.answer("GET", "/mesh", "", http.StatusOK, &out)
	return out
}

func (s seen) names() string {
	var out []string
	for _, n := range s.Nodes {
		if n.Can != "out" {
			out = append(out, n.Name)
		}
	}
	slices.Sort(out)
	return strings.Join(out, " ")
}

// A network is made, joined, changed, taken from and left from the panel, each at once, and
// the configuration goes with it.
func TestANetworkFromThePanel(t *testing.T) {
	desk, phone := newPanelled(t, `nodes = ["tsubasa://pw@192.0.2.1:9000#a"]`), newPanelled(t, `nodes = []`)
	if s := desk.sees(); s.State != meshOff {
		t.Fatalf("before there is a network: %+v", s)
	}
	desk.ask("/mesh", `{"do": "invite"}`, http.StatusBadRequest)
	desk.ask("/mesh/new", `{"name": "My Desk"}`, http.StatusBadRequest)
	if s := desk.sees(); s.State != meshOff {
		t.Fatalf("one that could not be made: %+v", s)
	}
	made := desk.ask("/mesh/new", `{"name": "desk"}`, http.StatusOK)
	if _, err := mesh.ParseOwner(made.Key); err != nil {
		t.Fatal(err)
	}
	if s := desk.sees(); s.State != meshIn || s.names() != "desk" || !strings.HasPrefix(s.Nodes[0].Inside, "10.") {
		t.Fatalf("a network of one: %+v", s)
	}
	_ = filepath.WalkDir(filepath.Dir(desk.cfg), func(path string, d os.DirEntry, _ error) error {
		if b, err := os.ReadFile(path); err == nil && strings.Contains(string(b), strings.TrimPrefix(made.Key, "tsubasa-owner:")) {
			t.Errorf("the network's key is kept in %s", path)
		}
		return nil
	})
	desk.asks(true)
	phone.asks(false)
	desk.ask("/mesh/new", `{"name": "desk"}`, http.StatusBadRequest) // it has one

	// Nobody can come in while no machine can be called.
	desk.ask("/mesh", `{"do": "invite", "can": "own"}`, http.StatusBadRequest)
	desk.ask("/mesh", `{"do": "change", "who": "desk", "can": "server"}`, http.StatusBadRequest) // that is not its to say
	desk.ask("/mesh", `{"do": "change", "who": "desk", "at": ["127.0.0.1:9"]}`, http.StatusOK)
	line := desk.ask("/mesh", `{"do": "invite", "can": "own"}`, http.StatusOK).Line
	if s := desk.sees(); s.names() != "desk" || len(s.Invitations) != 1 || s.Invitations[0].Can != "open,leave,manage,admit" {
		t.Fatalf("with an invitation out: %+v", s)
	}
	phone.ask("/mesh/join", `{"line": "tsubasa-join:AAAA"}`, http.StatusBadRequest)
	phone.ask("/mesh/join", `{"line": "`+line+`", "name": "phone"}`, http.StatusOK)
	if s := phone.sees(); s.State != meshComing {
		t.Fatalf("a machine that was invited, and has reached nobody: %+v", s)
	}
	phone.ask("/mesh/join", `{"line": "`+line+`"}`, http.StatusBadRequest)

	theNode.Store(desk.meshNode)
	if at, ok := insideNamed("desk.internal"); !ok || len(at) != 1 || at[0].String() != "10.9.0.2" {
		t.Fatalf("this machine itself: %v %v", at, ok) // no route leads to its address inside
	}
	if !insideAsked(netip.MustParseAddr("10.9.0.1")) || insideAsked(netip.MustParseAddr("1.1.1.1")) {
		t.Fatal("the system asks somewhere else")
	}
	for _, other := range []string{"attic.internal", "invitation.internal", "phone", "phone.example"} {
		if _, ok := insideNamed(other); ok {
			t.Fatalf("%s is a machine", other)
		}
	}

	phone.ask("/mesh/leave", "", http.StatusOK)
	if got := phone.sees(); got.State != meshOff {
		t.Fatalf("having left: %+v", got)
	}
	phone.asks(false)
	if text, err := os.ReadFile(phone.cfg); err != nil || strings.Contains(string(text), "mesh") {
		t.Fatalf("the configuration of one that has left: %v\n%s", err, text)
	}
	doc, err := conf.ParseFile(desk.cfg)
	if err != nil || doc.Str("mesh.dir", "") != meshFiles {
		t.Fatalf("the configuration of the first: %v", err)
	}
	// Who has left a network can make another, as another machine.
	was := desk.sees().Nodes[0].ID
	desk.ask("/mesh/leave", "", http.StatusOK)
	desk.ask("/mesh/new", `{"name": "desk"}`, http.StatusOK)
	if s := desk.sees(); s.State != meshIn || s.names() != "desk" || s.Nodes[0].ID == was {
		t.Fatalf("a second network: %+v", s)
	}
}

// A directory that is set, and has a key alone in it, is no network: the machine comes into one
// by a line as any other does, with that key.
func TestAKeyAloneIsNoNetwork(t *testing.T) {
	desk := newPanelled(t, `nodes = []`)
	desk.ask("/mesh/new", `{"name": "desk"}`, http.StatusOK)
	desk.ask("/mesh", `{"do": "change", "who": "desk", "at": ["127.0.0.1:9"]}`, http.StatusOK)
	line := desk.ask("/mesh", `{"do": "invite", "can": "own"}`, http.StatusOK).Line

	cfg := filepath.Join(t.TempDir(), "yamabiko.toml")
	dir := mesh.Dir(filepath.Join(filepath.Dir(cfg), meshFiles))
	key, err := dir.Key()
	if err == nil {
		err = os.WriteFile(cfg, []byte("nodes = []\ntun-addr = \"10.9.0.2/24\"\n[mesh]\ndir = \""+meshFiles+"\"\n"), 0o600)
	}
	if err != nil {
		t.Fatal(err)
	}
	phone := runPanelled(t, cfg, false)
	if s := phone.sees(); s.State != meshOff || s.Error != "" {
		t.Fatalf("with a key alone: %+v", s)
	}
	phone.ask("/mesh/join", `{"line": "`+line+`", "name": "phone"}`, http.StatusOK)
	if s := phone.sees(); s.State != meshComing || s.Error != "" {
		t.Fatalf("invited: %+v", s)
	}
	if k, err := dir.Key(); err != nil || k.Public() != key.Public() {
		t.Fatalf("its key is another: %v", err)
	}
}

// What is said of the machines of a network is said from the panel of any that may.
func TestTheMachinesFromThePanel(t *testing.T) {
	desk := newPanelled(t, `nodes = []`)
	dir := mesh.Dir(filepath.Join(filepath.Dir(desk.cfg), meshFiles))
	aNetwork(t, map[string]mesh.Dir{"desk": dir}, mesh.Cert{Name: "first", Can: mesh.Own}, mesh.Cert{Name: "desk", Can: mesh.Own},
		mesh.Cert{Name: "server", Can: mesh.Serves}, mesh.Cert{Name: "tv", Can: mesh.Own})
	if err := desk.configure(meshFiles); err != nil {
		t.Fatal(err)
	}
	of := func(name string) (id, can, in string) {
		for _, n := range desk.sees().Nodes {
			if n.Name == name && n.Can != "out" {
				return n.ID, n.Can, n.Inside
			}
		}
		return "", "", ""
	}
	id, _, in := of("tv")
	desk.ask("/mesh", `{"do": "change", "who": "`+id+`", "name": "server"}`, http.StatusConflict)
	desk.ask("/mesh", `{"do": "change", "who": "first", "name": "last"}`, http.StatusBadRequest)
	desk.ask("/mesh", `{"do": "change", "who": "tv", "behind": ["192.168.7.1/24"]}`, http.StatusBadRequest)
	desk.ask("/mesh", `{"do": "change", "who": "tv", "can": "everything"}`, http.StatusBadRequest)
	desk.ask("/mesh", `{"do": "change", "who": "`+id+`", "name": "screen", "can": "server", "behind": ["192.168.7.0/24"]}`, http.StatusOK)
	if is, can, at := of("screen"); is != id || can != "relay,exit,leave" || at != in {
		t.Fatalf("changed it is %s, may %s, and is at %s, and not %s", is, can, at, in)
	}
	if at, ok := insideNamed("screen.internal"); !ok || len(at) != 1 || at[0].String() != in {
		t.Fatalf("screen.internal: %v %v", at, ok)
	}
	desk.ask("/mesh", `{"do": "change", "who": "screen", "can": "exit"}`, http.StatusOK)
	if _, can, _ := of("screen"); can != "exit" {
		t.Fatalf("it may %s", can)
	}
	desk.ask("/mesh", `{"do": "with", "who": "screen"}`, http.StatusOK)
	if _, can, _ := of("screen"); can != "exit" {
		t.Fatal("who was only asked about is out")
	}
	desk.ask("/mesh", `{"do": "out", "who": "screen"}`, http.StatusOK)
	if _, ok := insideNamed("screen.internal"); ok {
		t.Fatal("a machine put out has its name")
	}
	if got := desk.sees().names(); got != "desk first server" {
		t.Fatalf("in the network are %s", got)
	}
}

func TestBesideTheAdaptersAddress(t *testing.T) {
	for own, want := range map[string]string{
		"10.9.0.2/24": "10.9.0.1", "10.9.0.1/24": "10.9.0.2", "10.9.0.2/30": "10.9.0.1",
		"10.9.0.2/31": "invalid IP", "10.9.0.2/32": "invalid IP",
	} {
		if got := beside(netip.MustParsePrefix(own)).String(); got != want {
			t.Errorf("beside %s: %s, want %s", own, got, want)
		}
	}
}
