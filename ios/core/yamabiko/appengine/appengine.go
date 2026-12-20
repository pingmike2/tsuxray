// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

// Package appengine is the data plane of model-B per-app routing. It sits
// between the TUN device and the tsubasa tunnel: every outbound packet is
// classified (internal/approute) and then dispatched by bucket —
//
//	proxy  → ride the tsubasa tunnel (the default; unchanged behaviour)
//	direct → source-NAT onto the physical NIC and send it out directly,
//	         bypassing the tunnel (internal/nat)
//	smart  → ride the tunnel, but redirect DNS to an overseas resolver so the
//	         app resolves geo-correct foreign addresses (internal/nat.DNSSteer)
//
// The actual byte-moving (TUN read/write, physical socket, tunnel writer) is
// injected as plain functions (Sinks), so the whole dispatch + NAT + DNS logic
// is exercised with fakes in tests — no TUN, sockets, or privileges required.
// Wiring real sinks (the relay client + a raw socket) is the platform step.
package appengine

import (
	"net/netip"
	"sync/atomic"
	"time"

	"github.com/AFK-in-RL/tsubasa/nat"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/approute"
)

// Sinks are the byte-moving primitives the engine drives. Any may be nil:
// a nil ToDirect makes the direct bucket fall back to the tunnel (so the engine
// runs safely as pure classification before the physical path is wired).
type Sinks struct {
	ToTunnel func([]byte) error // proxy/smart egress: the tsubasa wire
	ToDirect func([]byte) error // direct egress: the physical NIC
	ToApp    func([]byte) error // deliver a packet up to the apps (TUN write)
}

// Stats is a snapshot of per-bucket activity for the control plane / GUI.
type Stats struct {
	Proxy         uint64 `json:"proxy"`
	Direct        uint64 `json:"direct"`
	Smart         uint64 `json:"smart"`
	DirectReplies uint64 `json:"direct_replies"`
	DNSSteered    uint64 `json:"dns_steered"`
	DirectFlows   int    `json:"direct_flows"` // live NAT conntrack entries
}

// Engine dispatches packets by bucket. Construct with New, then call Outbound
// for TUN→out packets, FromPhysical for direct-flow replies, and FromTunnel for
// tunnel replies.
type Engine struct {
	router *approute.Router
	nat    *nat.Table    // nil if no local address (direct disabled)
	dns    *nat.DNSSteer // nil if no resolver (smart == plain proxy)
	sinks  Sinks

	cProxy, cDirect, cSmart   atomic.Uint64
	cDirectReplies, cDNSSteer atomic.Uint64
}

// New builds an engine. localIP is the physical NIC address to SNAT direct
// flows onto (zero disables the direct bucket); dnsResolver is the overseas
// resolver for the smart bucket (zero disables DNS steering).
func New(router *approute.Router, localIP, dnsResolver netip.Addr, sinks Sinks) *Engine {
	if router == nil {
		router = approute.NewRouter(nil, nil)
	}
	e := &Engine{router: router, sinks: sinks}
	if localIP.Is4() {
		e.nat = nat.New(localIP)
	}
	if dnsResolver.Is4() {
		e.dns = nat.NewDNSSteer(dnsResolver)
	}
	return e
}

// Outbound classifies a packet read from the TUN and dispatches it. It returns
// the bucket it chose (useful for logging) and any sink error.
func (e *Engine) Outbound(pkt []byte) (approute.Bucket, error) {
	d, _ := e.router.DecidePacket(pkt)
	switch d.Bucket {
	case approute.Direct:
		e.cDirect.Add(1)
		// Hand to the direct sink (netstack inject, or raw-socket after SNAT).
		// Fall back to the tunnel if there's no direct path or it can't NAT.
		if e.sinks.ToDirect != nil && (e.nat == nil || e.nat.Outbound(pkt)) {
			return approute.Direct, e.sinks.ToDirect(pkt)
		}
		return approute.Direct, e.tunnel(pkt)
	case approute.Smart:
		e.cSmart.Add(1)
		if e.dns != nil && e.dns.Query(pkt) {
			e.cDNSSteer.Add(1)
		}
		return approute.Smart, e.tunnel(pkt)
	default:
		e.cProxy.Add(1)
		return approute.Proxy, e.tunnel(pkt)
	}
}

// FromPhysical handles a packet arriving on the physical NIC — a reply to a
// direct flow. It reverses the NAT and delivers it to the apps. Packets that
// match no tracked direct flow are dropped (not ours).
func (e *Engine) FromPhysical(pkt []byte) error {
	if e.nat != nil && e.nat.Inbound(pkt) {
		e.cDirectReplies.Add(1)
		return e.app(pkt)
	}
	return nil
}

// FromTunnel handles a packet arriving from the tsubasa tunnel (a proxy/smart
// reply). It restores any steered DNS source, then delivers it to the apps.
func (e *Engine) FromTunnel(pkt []byte) error {
	if e.dns != nil {
		e.dns.Reply(pkt) // no-op unless this is a steered DNS answer
	}
	return e.app(pkt)
}

// RouteOutbound is the pull-model entry point for the relay client: it
// classifies a packet read from the TUN, dispatches direct flows out-of-band
// (SNAT + physical NIC) and steers smart DNS in place, then reports whether the
// caller should tunnel the (possibly rewritten) packet. Direct flows fall back
// to "tunnel it" whenever there is no physical path yet, so connectivity is
// preserved. This is the counterpart of Outbound for callers that own the
// tunnel egress themselves (and so pass no ToTunnel sink).
func (e *Engine) RouteOutbound(pkt []byte) (forward bool) {
	d, _ := e.router.DecidePacket(pkt)
	switch d.Bucket {
	case approute.Direct:
		e.cDirect.Add(1)
		if e.sinks.ToDirect != nil {
			// Raw-socket mode SNATs first; netstack mode (nat==nil) hands the
			// raw packet to the stack, which terminates and re-dials it.
			var original []byte
			if e.nat != nil {
				original = append([]byte(nil), pkt...)
				if !e.nat.Outbound(pkt) {
					return true // can't NAT (e.g. ICMP) -> tunnel fallback
				}
			}
			if e.sinks.ToDirect(pkt) == nil {
				return false // handled out-of-band; don't tunnel
			}
			if original != nil {
				copy(pkt, original) // tunnel fallback must use the app's original packet, not the SNAT'd direct copy
			}
		}
		return true
	case approute.Smart:
		e.cSmart.Add(1)
		if e.dns != nil && e.dns.Query(pkt) {
			e.cDNSSteer.Add(1)
		}
		return true
	default:
		e.cProxy.Add(1)
		return true
	}
}

// RouteInbound post-processes a tunnel reply in place before the caller writes
// it to the TUN: it restores a steered DNS source (no-op for anything else).
// It always lets the packet through.
func (e *Engine) RouteInbound(pkt []byte) bool {
	if e.dns != nil {
		e.dns.Reply(pkt)
	}
	return true
}

// Maintain expires idle NAT/DNS state; call it periodically.
func (e *Engine) Maintain(maxIdle time.Duration) {
	if e.nat != nil {
		e.nat.Cleanup(maxIdle)
	}
	if e.dns != nil {
		e.dns.Cleanup(maxIdle)
	}
}

// Snapshot returns current counters for the control plane.
func (e *Engine) Snapshot() Stats {
	s := Stats{
		Proxy:         e.cProxy.Load(),
		Direct:        e.cDirect.Load(),
		Smart:         e.cSmart.Load(),
		DirectReplies: e.cDirectReplies.Load(),
		DNSSteered:    e.cDNSSteer.Load(),
	}
	if e.nat != nil {
		s.DirectFlows = e.nat.Len()
	}
	return s
}

func (e *Engine) tunnel(pkt []byte) error {
	if e.sinks.ToTunnel == nil {
		return nil
	}
	return e.sinks.ToTunnel(pkt)
}

func (e *Engine) app(pkt []byte) error {
	if e.sinks.ToApp == nil {
		return nil
	}
	return e.sinks.ToApp(pkt)
}
