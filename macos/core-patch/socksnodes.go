// TsuXray local patch: multi-node and per-lane routing for the SOCKS/HTTP
// local-proxy mode. Each node used by the active lane or a policy lane gets
// its own relay client (streams + netstack fallback); route.rules/[lanes]
// choose which client dials each proxied connection.
package yamabiko

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/netip"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/tsubasa/link"
	"github.com/AFK-in-RL/tsubasa/metrics"
	"github.com/AFK-in-RL/tsubasa/netstack"
	"github.com/AFK-in-RL/tsubasa/news"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/AFK-in-RL/tsubasa/subscribe"
	"github.com/AFK-in-RL/yamabiko/internal/flows"
	"github.com/AFK-in-RL/yamabiko/internal/socks"
)

// socksNodeClient is one node of the proxy: its relay client, its own
// netstack (for UDP/fallback packets) and the stream dialer that carries a
// connection through it.
type socksNodeClient struct {
	name     string
	client   *relay.Client
	dialer   *streamDialer
	ns       *netstack.Originator
	cancel   context.CancelFunc
	ready    chan struct{}
	readyOne sync.Once
	failed   atomic.Pointer[string]
}

func (n *socksNodeClient) markReady() {
	n.readyOne.Do(func() { close(n.ready) })
}

func (n *socksNodeClient) fail(err error) {
	msg := err.Error()
	n.failed.Store(&msg)
	n.markReady()
}

// dial waits for the node's session, then carries the connection through it.
// A lane whose exit has not answered is refused (as TUN mode closes it).
func (n *socksNodeClient) dial(ctx context.Context, network, addr string) (net.Conn, error) {
	timer := time.NewTimer(5 * time.Second)
	defer timer.Stop()
	select {
	case <-n.ready:
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-timer.C:
		return nil, fmt.Errorf("lane exit %q has not answered yet", n.name)
	}
	if why := n.failed.Load(); why != nil {
		return nil, errors.New(*why)
	}
	return n.dialer.DialContext(ctx, network, addr)
}

func (n *socksNodeClient) close() {
	if n.cancel != nil {
		n.cancel()
	}
	if n.ns != nil {
		n.ns.Close()
	}
}

// newSocksNodeClient builds the client for one node: its own originator
// netstack, relay client (via chain when the node names one) and dialer.
func newSocksNodeClient(parent context.Context, base relay.Config, n subscribe.Node, addr *net.UDPAddr,
	local netip.Addr, local6 netip.Prefix, resolver netip.Addr, mtu uint32, keepalive time.Duration,
	streamsTCP, streamsUDP bool) (*socksNodeClient, error) {
	nb := applyNode(base, n, base.PSK)
	if err := nb.Cfg.Validate(); err != nil {
		return nil, fmt.Errorf("node %q config: %v", n.Name, err)
	}
	if w := relay.ObfsWarning(nb.Cfg.Obfs || nb.Cfg.Look != "", addr.String()); w != "" {
		log.Printf("yamabiko: %s", w)
	}
	if w := relay.PrefixWarning(nb.Cfg.Transport, nb.Cfg.Obfs, nb.Cfg.ObfsPrefix, nb.Cfg.Look, addr.String()); w != "" {
		log.Printf("yamabiko: %s", w)
	}
	ctx, cancel := context.WithCancel(parent)
	q := make(chan []byte, 512)
	ns, err := netstack.NewOriginator(mtu, local, resolver, func(p []byte) error {
		select {
		case q <- append([]byte(nil), p...):
		default: // drop on overflow rather than stall the stack
		}
		return nil
	})
	if err != nil {
		cancel()
		return nil, err
	}
	if local6.IsValid() {
		if err := ns.AddAddress(local6.Addr()); err != nil {
			cancel()
			ns.Close()
			return nil, err
		}
	}
	go ns.Run(ctx)
	app := &originatorApp{ns: ns, q: q, wake: make(chan struct{}, 1)}
	var client *relay.Client
	if nb.Via != nil {
		hop, inner := nb.Cfg, nb.Cfg
		hop.PSK = nb.Via
		inner.MaxWire, _ = relay.CarriedSizes(nb.Cfg.MaxWire)
		client = relay.NewCarriedClientVia(app, []*net.UDPAddr{addr}, hop, inner, keepalive)
	} else {
		client = relay.NewPacketClient(app, []*net.UDPAddr{addr}, nb.Cfg, keepalive)
	}
	dialer := &streamDialer{fallback: ns}
	if streamsUDP {
		dialer.udp = client
	}
	if streamsTCP {
		dialer.streams = client
	}
	return &socksNodeClient{name: n.Name, client: client, dialer: dialer, ns: ns, cancel: cancel, ready: make(chan struct{})}, nil
}

// socksPool is the proxy's transport as the control plane sees it: the
// default lane's node is the active one; the rest run for their lanes.
type socksPool struct {
	ctx         context.Context
	names       []string
	nodes       map[string]*socksNodeClient
	defaultName string
	activeIdx   int
	view        *flowsView
	router      *socksRoute
	ready       atomic.Bool
	defaultErr  atomic.Pointer[string]
}

func (p *socksPool) node(name string) *socksNodeClient { return p.nodes[name] }

func (p *socksPool) Start(ctx context.Context) error {
	def := p.nodes[p.defaultName]
	if def == nil {
		err := fmt.Errorf("active node %q is not available", p.defaultName)
		msg := err.Error()
		p.defaultErr.Store(&msg)
		return err
	}
	// Start the lane-only nodes beside the default one, so they are up when
	// the first connection for a lane arrives.
	for name, n := range p.nodes {
		if name == p.defaultName {
			continue
		}
		go func(n *socksNodeClient) {
			if err := n.client.Start(ctx); err != nil {
				if ctx.Err() == nil {
					n.fail(err)
				}
				return
			}
			n.markReady()
			log.Printf("yamabiko: node %q is up (lane exit ready)", n.name)
		}(n)
	}
	if err := def.client.Start(ctx); err != nil {
		if ctx.Err() == nil {
			msg := err.Error()
			p.defaultErr.Store(&msg)
		}
		return err
	}
	def.markReady()
	p.ready.Store(true)
	return nil
}

func (p *socksPool) defaultNode() *socksNodeClient { return p.nodes[p.defaultName] }

func (p *socksPool) Stats() relay.Stats {
	if n := p.defaultNode(); n != nil {
		return n.client.Stats()
	}
	return relay.Stats{}
}

func (p *socksPool) Hops() []link.HopStatus {
	if n := p.defaultNode(); n != nil {
		return n.client.Hops()
	}
	return nil
}

// Paths is how each path of the default node's session stands, so /status
// carries the same multi-path view in local-proxy mode as in TUN mode.
func (p *socksPool) Paths() []link.PathStat {
	if n := p.defaultNode(); n != nil {
		return n.client.Paths()
	}
	return nil
}

func (p *socksPool) ActiveServer() int   { return p.activeIdx }
func (p *socksPool) ServerCount() int    { return len(p.names) }
func (p *socksPool) SwitchTo(i int) error {
	if i == p.activeIdx {
		return nil
	}
	return errors.New("local proxy: switching the default node needs a restart")
}

func (p *socksPool) Waiting() (name, problem string, waiting bool) {
	if p.ready.Load() {
		return "", "", false
	}
	name = p.defaultName
	if why := p.defaultErr.Load(); why != nil {
		problem = *why
	}
	return name, problem, true
}

func (p *socksPool) Flows() []flowView    { return p.view.look(nil, "") }
func (p *socksPool) FlowNews() *news.News { return &p.view.book.News }
func (p *socksPool) CutFlows(name string) int { return p.view.cut(name) }

// runSocksNodes runs the SOCKS/HTTP proxy with nodes = [...] and [lanes]:
// every node used by the active lane or a policy lane gets its own client,
// and each proxied connection is routed by route.rules / route.direct /
// route.domestic / [lanes].
func runSocksNodes(parent context.Context, doc *conf.Doc, cfg relay.Config, nodes []subscribe.Node, socksAddr, cfgPath string, ready func(net.Addr)) error {
	ctx, stop := context.WithCancel(parent)
	defer stop()

	localPfx, local6 := tunAddrs(doc) // validated at startup
	router, err := newSocksRoute(doc, cfgPath)
	if err != nil {
		return err
	}
	activeNode, ok := pickNode(nodes, configActive(doc))
	if !ok {
		return fmt.Errorf("active node %q does not exist", doc.Str("active", ""))
	}
	router.defaultExit = activeNode.Name
	lanes, err := lanesFromDoc(doc)
	if err != nil {
		return err
	}
	if nr, ar, dr, ln := router.count(); nr+ar+dr+ln > 0 {
		log.Printf("yamabiko: SOCKS split routing ON: %d name rules, %d address rules, %d direct CIDRs, %d lanes (default node %q)", nr, ar, dr, ln, activeNode.Name)
	}

	resolver, err := parseIPv4ConfigAddr("apps.smart-dns", doc.Str("apps.smart-dns", "1.1.1.1"), "1.1.1.1")
	if err != nil {
		return err
	}
	mtu := uint32(tunMTU(doc))
	keepalive := doc.Dur("keepalive", defaultKeepalive)
	streamsTCP, streamsUDP := doc.Bool("streams.tcp", true), doc.Bool("streams.udp", false)

	nodeByName := make(map[string]subscribe.Node, len(nodes))
	nodeNames := make([]string, 0, len(nodes))
	for _, n := range nodes {
		nodeByName[n.Name] = n
		nodeNames = append(nodeNames, n.Name)
	}
	// Nodes to bring up: the active/default one and every node a lane names.
	used := map[string]bool{activeNode.Name: true}
	for _, targets := range lanes {
		for _, target := range targets {
			t := strings.TrimSpace(target)
			switch strings.ToLower(t) {
			case "", "proxy", "direct", "block", "reject":
				continue
			}
			if _, ok := nodeByName[t]; ok {
				used[t] = true
			} else {
				log.Printf("yamabiko: lane is set to %q, which is no node of the config; its connections are refused", t)
			}
		}
	}
	resolved := resolveNodes(ctx, nodes)
	clients := map[string]*socksNodeClient{}
	defer func() {
		for _, n := range clients {
			n.close()
		}
	}()
	for _, n := range nodes {
		if !used[n.Name] {
			continue
		}
		addr := resolved[n.Server]
		if addr == nil {
			var rerr error
			if addr, rerr = net.ResolveUDPAddr("udp", n.Server); rerr != nil {
				if n.Name == activeNode.Name {
					return fmt.Errorf("node %q address %q: %v", n.Name, n.Server, rerr)
				}
				log.Printf("yamabiko: node %q address %q: %v; its lane stays closed", n.Name, n.Server, rerr)
				continue
			}
		}
		nc, cerr := newSocksNodeClient(ctx, cfg, n, addr, localPfx.Addr(), local6, resolver, mtu, keepalive, streamsTCP, streamsUDP)
		if cerr != nil {
			if n.Name == activeNode.Name {
				return cerr
			}
			log.Printf("yamabiko: node %q: %v; its lane stays closed", n.Name, cerr)
			continue
		}
		clients[n.Name] = nc
		log.Printf("yamabiko: reaching node %q via %s (transport=%s obfs=%v)", n.Name, addr, n.Transport, n.Obfs)
	}
	if clients[activeNode.Name] == nil {
		return fmt.Errorf("active node %q could not be prepared", activeNode.Name)
	}
	activeIdx := 0
	for i, name := range nodeNames {
		if name == activeNode.Name {
			activeIdx = i
			break
		}
	}
	view := newFlowsView()
	pool := &socksPool{ctx: ctx, names: nodeNames, nodes: clients, defaultName: activeNode.Name, activeIdx: activeIdx, view: view, router: router}

	var changed <-chan struct{}
	if cfgPath != "" {
		changed = conf.Changes(ctx, cfgPath)
	}
	if addr := controlOf(doc); addr != "" {
		stopControl, where, err := runControl(addr, pool, nodeNames, cfgPath, nil, nil, stop)
		if err != nil {
			return errors.New("control plane: " + err.Error())
		}
		defer stopControl()
		log.Printf("yamabiko: control plane at %s", where)
	}
	if err := pool.Start(ctx); err != nil {
		if ctx.Err() != nil {
			return nil
		}
		return err
	}

	ln, err := net.Listen("tcp", socksAddr)
	if err != nil {
		return err
	}
	defer ln.Close()
	socksDone := make(chan error, 1)
	dialer := dialFunc(func(ctx context.Context, network, addr string) (net.Conn, error) {
		return router.dial(ctx, network, addr, nil, clients)
	})
	access, err := socksAccess(doc)
	if err != nil {
		return err
	}
	access.Logf = log.Printf
	inbound := socks.NewServer(ln, bookedDialer{dialer, view, socks.Client, func(k flowKey) flows.Way {
		act := router.action(k.Dst.String())
		return flows.Way{Exit: act.exit, Lane: act.lane}
	}})
	if err := inbound.SetAccess(access); err != nil {
		return err
	}
	go func() { socksDone <- inbound.Run(ctx) }()
	if ready != nil {
		ready(ln.Addr())
	}
	go watchSocksAccess(ctx, changed, cfgPath, inbound, socksAddr)
	log.Printf("yamabiko: SOCKS5/HTTP inbound on %s -> tsubasa nodes (default %q, %d active clients, %d lanes; system-proxy mode, no TUN); serves %s",
		socksAddr, activeNode.Name, len(clients), len(lanes), describeSocksAccess(socksAddr, access))

	if addr := strings.TrimSpace(doc.Str("metrics", "")); addr != "" {
		undo, err := metrics.Serve(addr, pool.Stats, pool.Hops)
		if err != nil {
			return fmt.Errorf("metrics: %v", err)
		}
		defer undo()
	}
	select {
	case <-ctx.Done():
		for _, n := range clients {
			waitWires(n.client)
		}
		return nil
	case err := <-socksDone:
		if err == nil {
			return errors.New("SOCKS/HTTP server stopped unexpectedly")
		}
		return err
	}
}
