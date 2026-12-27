// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"cmp"
	"context"
	"errors"
	"fmt"
	"log"
	"maps"
	"net"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/tsubasa/netcfg"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/subscribe"
)

// movingParts is what a move needs of the run that started.
type movingParts struct {
	doc       *conf.Doc
	cfgPath   string
	cfg       relay.Config // the base: routers, FEC, ...; a node's own settings go over it
	nodes     []subscribe.Node
	haveNode  bool
	active    string
	exitNames []string
	addrs     []*net.UDPAddr // the exits, in order
	servers   *addrSet       // outside the tunnel since the start; and those that are kept there since
	keepalive time.Duration
	hosts     func() *netcfg.HostRoutes // routes for single addresses, which the names desk has too
	devName   string
	// systemAdapter: the adapter is the system's, as a phone's VPN service
	// has it. The system keeps this program's own sockets outside it, so a
	// server needs no route to stay outside, and this program has none to give.
	systemAdapter bool
	known         map[string]*net.UDPAddr // the nodes' servers as they were resolved at the start: with such an adapter, whose names these are to be asked of
}

// addrSet is a set of addresses, kept and asked at once by several.
type addrSet struct{ sync.Map }

func newAddrSet(list []*net.UDPAddr) *addrSet {
	s := new(addrSet)
	for _, a := range list {
		if ip, ok := netip.AddrFromSlice(a.IP); ok {
			s.Store(ip.Unmap(), true)
		}
	}
	return s
}

func (s *addrSet) has(a netip.Addr) bool {
	_, ok := s.Load(a)
	return ok
}

// newMovingTunnel is a client that can move while the run lasts: between
// the exits (one password and transport), or between the nodes (each its
// own), as the config has them.
func newMovingTunnel(ctx context.Context, mux *tunMux, p movingParts) *liveClient {
	names := slices.Clone(p.exitNames)
	if p.haveNode {
		names = names[:0]
		for _, n := range p.nodes {
			names = append(names, n.Name)
		}
	}
	l := newLiveClient(ctx, mux, names, p.haveNode, p.active)
	l.chosen = !p.haveNode || strings.TrimSpace(p.doc.Str("active", "")) != "" // the exits try one another by themselves

	var pinMu sync.Mutex
	pin := func(a *net.UDPAddr) error {
		ip, ok := netip.AddrFromSlice(a.IP)
		if !ok {
			return fmt.Errorf("bad address %v", a)
		}
		ip = ip.Unmap()
		pinMu.Lock()
		defer pinMu.Unlock()
		if p.systemAdapter || p.servers.has(ip) || netcfg.Near(p.devName, ip) {
			return nil
		}
		if !ip.Is4() {
			return fmt.Errorf("%v was not resolvable at the start, and an IPv6 server can only be kept outside the tunnel then: restart to use it", ip)
		}
		if err := p.hosts().Set(ip, false); err != nil && !errors.Is(err, netcfg.ErrHostRouteTaken) { // one that is there leads outside too
			return err
		}
		p.servers.Store(ip, true)
		return nil
	}
	l.pin = pin

	if p.haveNode {
		nodesNow := func() []subscribe.Node { // as the config says now: a subscription may have changed it
			if p.cfgPath != "" {
				if d, err := conf.ParseFile(p.cfgPath); err == nil {
					if ns, err := nodesFromDoc(d); err == nil {
						return ns
					}
				}
			}
			return p.nodes
		}
		l.links = func() map[netip.AddrPort][]string {
			nodes := nodesNow()
			return linksOf(nodes, resolveNodes(ctx, nodes))
		}
		l.build = func(name string, port *tunPort) (relay.Transport, int, error) {
			nodes := nodesNow()
			i := slices.IndexFunc(nodes, func(n subscribe.Node) bool { return n.Name == name })
			if i < 0 {
				return nil, 0, errors.New("no such node in the config")
			}
			nb := applyNode(p.cfg, nodes[i], p.cfg.PSK)
			if err := nb.Cfg.Validate(); err != nil {
				return nil, 0, err
			}
			a := p.known[nb.Addr]
			if a == nil {
				var err error
				if a, err = net.ResolveUDPAddr("udp", nb.Addr); err != nil {
					return nil, 0, err
				}
			}
			if err := pin(a); err != nil {
				return nil, 0, err
			}
			if err := wireOutside(nb.Cfg.Control, a, p.devName); err != nil {
				return nil, 0, err
			}
			nb.Cfg.Also = slices.DeleteFunc(nb.Cfg.Also, func(a netip.AddrPort) bool {
				err := pin(net.UDPAddrFromAddrPort(a))
				if err != nil {
					log.Printf("yamabiko: node %q goes without its way by %v: %v", name, a, err)
				}
				return err != nil
			})
			log.Printf("yamabiko: reaching node %q via %s (transport=%s obfs=%v)", name, a, nodes[i].Transport, nb.Cfg.Obfs)
			return nodeClient(nb, a, port, p.keepalive), slices.Index(names, name), nil
		}
		return l
	}
	l.links = func() map[netip.AddrPort][]string {
		at := map[netip.AddrPort][]string{}
		for i, a := range p.addrs {
			to := netip.AddrPortFrom(a.AddrPort().Addr().Unmap(), uint16(a.Port))
			at[to] = append(at[to], names[i])
		}
		return at
	}
	l.build = func(name string, port *tunPort) (relay.Transport, int, error) {
		i := slices.Index(p.exitNames, name)
		if i < 0 || i >= len(p.addrs) {
			return nil, 0, errUnknownTarget
		}
		// The same transport the run settled on, starting at that exit (the
		// others stay its fall-backs, as at the start).
		rot := append(slices.Clone(p.addrs[i:]), p.addrs[:i]...)
		if err := wireOutside(p.cfg.Control, rot[0], p.devName); err != nil {
			return nil, 0, err
		}
		return relay.NewPacketClient(port, rot, p.cfg, p.keepalive), i, nil
	}
	return l
}

// linksOf is the nodes by the addresses their links go to, their servers resolved. A link by way
// of relays goes to the first of those, and says nothing of where its server is.
func linksOf(nodes []subscribe.Node, servers map[string]*net.UDPAddr) map[netip.AddrPort][]string {
	at := map[netip.AddrPort][]string{}
	for _, n := range nodes {
		a := servers[n.Server]
		if a == nil || n.Via != "" {
			continue
		}
		for _, w := range append(n.Ways(), a.AddrPort()) {
			to := netip.AddrPortFrom(w.Addr().Unmap(), cmp.Or(w.Port(), uint16(a.Port)))
			at[to] = append(at[to], n.Name)
		}
	}
	return at
}

// nodeClient is the client for a node at a resolved address.
func nodeClient(nb nodeBuild, a *net.UDPAddr, port *tunPort, keepalive time.Duration) relay.Transport {
	if w := relay.ObfsWarning(nb.Cfg.Obfs || nb.Cfg.Look != "", a.String()); w != "" {
		log.Printf("yamabiko: %s", w)
	}
	if w := relay.PrefixWarning(nb.Cfg.Transport, nb.Cfg.Obfs, nb.Cfg.ObfsPrefix, nb.Cfg.Look, a.String()); w != "" {
		log.Printf("yamabiko: %s", w)
	}
	if nb.Via != nil {
		// The node's wire settings are for the hop to the first relay.
		hop, inner := nb.Cfg, nb.Cfg
		hop.PSK = nb.Via
		inner.MaxWire, _ = relay.CarriedSizes(nb.Cfg.MaxWire)
		return relay.NewCarriedClientVia(port, []*net.UDPAddr{a}, hop, inner, keepalive)
	}
	return relay.NewPacketClient(port, []*net.UDPAddr{a}, nb.Cfg, keepalive)
}

// resolveNodes resolves the nodes' servers, in three seconds at most: those
// that do not resolve now are kept outside the tunnel by a single-address
// route if the run moves to them.
func resolveNodes(ctx context.Context, nodes []subscribe.Node) map[string]*net.UDPAddr {
	ctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	var mu sync.Mutex
	out := map[string]*net.UDPAddr{}
	var wg sync.WaitGroup
	for _, n := range nodes {
		wg.Add(1)
		go func(server string) {
			defer wg.Done()
			host, port, err := net.SplitHostPort(server)
			if err != nil {
				return
			}
			ips, err := net.DefaultResolver.LookupNetIP(ctx, "ip", host)
			if err != nil || len(ips) == 0 {
				return
			}
			ip := ips[0]
			for _, c := range ips {
				if c.Unmap().Is4() {
					ip = c
					break
				}
			}
			a, err := net.ResolveUDPAddr("udp", net.JoinHostPort(ip.Unmap().String(), port))
			if err != nil {
				return
			}
			mu.Lock()
			out[server] = a
			mu.Unlock()
		}(n.Server)
	}
	wg.Wait()
	return out
}

var ipv6WayOut = netcfg.IPv6WayOut // a test's

// nodeAddrs is the addresses of the nodes' servers that resolve now, and of the further
// ways to them (also= in a link): of IPv6 where this host has it by another interface than
// tunName. Elsewhere no route can be made to one, and one such node kept all from starting.
func nodeAddrs(ctx context.Context, nodes []subscribe.Node, tunName string) []*net.UDPAddr {
	out := slices.Collect(maps.Values(resolveNodes(ctx, nodes)))
	for _, n := range nodes {
		for _, w := range n.Ways() {
			out = append(out, net.UDPAddrFromAddrPort(w))
		}
	}
	if _, six := ipv6WayOut(tunName); !six {
		out = slices.DeleteFunc(out, func(a *net.UDPAddr) bool { return a.IP.To4() == nil })
	}
	return out
}
