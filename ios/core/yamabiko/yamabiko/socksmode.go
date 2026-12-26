// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"errors"
	"log"
	"net"
	"strings"
	"sync/atomic"
	"time"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/tsubasa/metrics"
	"github.com/AFK-in-RL/tsubasa/news"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/flows"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/netstack"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/socks"
)

// originatorApp bridges the tsubasa client's packet I/O to a netstack Originator:
// packets the originator emits (toward proxied targets) are tunnelled, and
// tunnelled replies are injected back into the stack.
type originatorApp struct {
	ns   *netstack.Originator
	q    chan []byte
	wake chan struct{} // WakeRead: a read that waits returns now
}

// WakeRead ends the wait of a ReadPacket under way, or of the next
// (relay.ReadWaker).
func (a *originatorApp) WakeRead() {
	select {
	case a.wake <- struct{}{}:
	default:
	}
}

func (a *originatorApp) ReadPacket() ([]byte, error) {
	select {
	case p := <-a.q:
		return p, nil
	case <-a.wake:
		return nil, relay.ErrNoPacket
	}
}
func (a *originatorApp) WritePacket(p []byte) error { a.ns.Inject(p); return nil }
func (a *originatorApp) Close() error               { return nil }

// streamOpener is a transport that carries streams (relay.Client over UDP).
type streamOpener interface {
	StreamsAvailable() bool
	OpenStream(addr string) (net.Conn, error)
}

// streamDialer sends a proxied TCP connection as a stream when the session
// carries them -- the exit opens the connection, and the long way is the
// stream layer's, repaired by retransmission -- and through the netstack,
// TCP inside the tunnel, when it does not.
type streamDialer struct {
	streams  streamOpener
	udp      datagramOpener // nil: UDP goes as packets (streams.udp = false, the default)
	fallback socks.Dialer
}

func (d streamDialer) DialContext(ctx context.Context, network, addr string) (net.Conn, error) {
	if d.udp != nil && (network == "udp" || network == "udp4" || network == "udp6") && d.udp.DatagramsAvailable() {
		f, err := d.udp.OpenUDP(addr)
		if err == nil {
			return &datagramConn{f: f, remote: addr}, nil
		}
		if !errors.Is(err, relay.ErrNoStreams) {
			return nil, err
		}
	}
	if d.streams != nil && (network == "tcp" || network == "tcp4" || network == "tcp6") && d.streams.StreamsAvailable() {
		c, err := d.streams.OpenStream(addr)
		if err == nil {
			return c, nil
		}
		if !errors.Is(err, relay.ErrNoStreams) {
			return nil, err
		}
	}
	return d.fallback.DialContext(ctx, network, addr)
}

// runSocksMode runs yamabiko as a local SOCKS5/HTTP proxy with NO TUN (no admin
// needed): a gVisor netstack originates each proxied connection's IP packets out
// over the tsubasa tunnel, and the SOCKS/HTTP inbound feeds it. v1 uses the
// legacy exits/server (addrs[0]) and all non-node transports.
//
// It runs until parent is done or the inbound fails. ready, when not nil, is
// called once the inbound is listening, with the address it listens on.
func runSocksMode(parent context.Context, doc *conf.Doc, cfg relay.Config, addrs []*net.UDPAddr, exitNames []string, socksAddr, cfgPath string, ready func(net.Addr)) error {
	if len(addrs) == 0 {
		return errors.New("socks-listen needs exits/server (nodes not supported in socks mode yet)")
	}
	ctx, stop := context.WithCancel(parent)
	defer stop()

	localPfx, local6 := tunAddrs(doc) // validated at startup

	resolver, err := parseIPv4ConfigAddr("apps.smart-dns", doc.Str("apps.smart-dns", "1.1.1.1"), "1.1.1.1")
	if err != nil {
		return err
	}
	mtu := uint32(tunMTU(doc))

	q := make(chan []byte, 512)
	ns, err := netstack.NewOriginator(mtu, localPfx.Addr(), resolver, func(p []byte) error {
		select {
		case q <- append([]byte(nil), p...):
		default: // drop on overflow rather than stall the stack
		}
		return nil
	})
	if err != nil {
		return err
	}
	defer ns.Close()
	if local6.IsValid() { // IPv6 is carried: a target that is an IPv6 address is reached as packets too
		if err := ns.AddAddress(local6.Addr()); err != nil {
			return err
		}
	}
	go ns.Run(ctx)
	app := &originatorApp{ns: ns, q: q, wake: make(chan struct{}, 1)}

	tp, err := parseYamabikoTransport(doc.Str("transport", "udp"))
	if err != nil {
		return err
	}
	cfg.Transport = relayTransportForYamabiko(tp)
	client := relay.NewPacketClient(app, addrs, cfg, doc.Dur("keepalive", 15*time.Second))
	var changed <-chan struct{} // from here on, for it may be long until the exit answers
	if cfgPath != "" {
		changed = conf.Changes(ctx, cfgPath)
	}
	// The control plane answers before the first session is up, and says
	// which exit is waited for.
	view := newFlowsView()
	seen := &firstSession{Client: client, exits: exitNames, view: view}
	if addr := controlOf(doc); addr != "" {
		controlExits := exitNames
		if n := client.ServerCount(); n >= 0 && n < len(controlExits) {
			controlExits = controlExits[:n]
		}
		stopControl, where, err := runControl(addr, seen, controlExits, cfgPath, nil, nil, nil, stop)
		if err != nil {
			return errors.New("control plane: " + err.Error())
		}
		defer stopControl()
		log.Printf("yamabiko: control plane at %s", where)
	}
	if err := client.Start(ctx); err != nil {
		return err
	}
	seen.up.Store(true)

	ln, err := net.Listen("tcp", socksAddr)
	if err != nil {
		return err
	}
	defer ln.Close()
	socksDone := make(chan error, 1)
	dialer := streamDialer{fallback: ns}
	if doc.Bool("streams.udp", false) {
		dialer.udp = client // SOCKS5 UDP as datagrams on streams, when the config says so
	}
	if doc.Bool("streams.tcp", true) {
		dialer.streams = client
		if client.StreamsAvailable() {
			log.Printf("yamabiko: the exit takes streams: proxied TCP ends here and the exit opens the connection")
		}
	}
	access, err := socksAccess(doc)
	if err != nil {
		return err
	}
	access.Logf = log.Printf
	inbound := socks.NewServer(ln, bookedDialer{dialer, view, socks.Client, func(string) flows.Way {
		return flows.Way{Exit: exitNames[max(0, min(client.ActiveServer(), len(exitNames)-1))]}
	}})
	if err := inbound.SetAccess(access); err != nil {
		return err
	}
	go func() { socksDone <- inbound.Run(ctx) }()
	if ready != nil {
		ready(ln.Addr())
	}
	go watchSocksAccess(ctx, changed, cfgPath, inbound, socksAddr)
	log.Printf("yamabiko: SOCKS5/HTTP inbound on %s -> tsubasa exit %s (system-proxy mode, no TUN); serves %s", socksAddr, addrs[client.ActiveServer()], describeSocksAccess(socksAddr, access))

	if addr := strings.TrimSpace(doc.Str("metrics", "")); addr != "" {
		stopMetrics, err := metrics.Serve(addr, client.Stats, client.Hops)
		if err != nil {
			return errors.New("metrics: " + err.Error())
		}
		defer stopMetrics()
		log.Printf("yamabiko: metrics at http://%s/", addr)
	}
	select {
	case <-ctx.Done():
		waitWires(client)
		return nil
	case err := <-socksDone:
		if err == nil {
			return errors.New("SOCKS/HTTP server stopped unexpectedly")
		}
		return err
	}
}

// firstSession is a proxy's client as the control plane sees it: until its
// first session is up it is waiting for an exit.
type firstSession struct {
	*relay.Client
	exits []string
	up    atomic.Bool
	view  *flowsView
}

// Flows is what is under way (flowsView).
func (f *firstSession) Flows() []flowView    { return f.view.look(nil, "") }
func (f *firstSession) FlowNews() *news.News { return &f.view.book.News }

// CutFlows closes the connections to name and to what is under it.
func (f *firstSession) CutFlows(name string) int { return f.view.cut(name) }

func (f *firstSession) Waiting() (name, problem string, waiting bool) {
	if f.up.Load() {
		return "", "", false
	}
	if i := f.ActiveServer(); i < len(f.exits) {
		name = f.exits[i]
	}
	return name, "", true
}

// socksTunAddr is the inner source address of a proxy whose config names none.
const socksTunAddr = "10.9.0.2/24"
