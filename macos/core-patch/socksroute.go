// TsuXray local patch: split routing and per-lane node selection for the
// SOCKS/HTTP local-proxy mode (upstream 313.33-313.71 ignores route rules,
// route.direct, route.domestic and lanes in socks mode).
package yamabiko

import (
	"context"
	"errors"
	"fmt"
	"log"
	"net"
	"net/netip"
	"strings"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/yamabiko/internal/names"
)

type socksKind int

const (
	socksKindNode socksKind = iota
	socksKindDirect
	socksKindBlock
)

type socksAction struct {
	kind socksKind
	exit string // node name; "" means the legacy single client
	lane string // lane name, for display
	why  string
}

func (a socksAction) String() string {
	switch a.kind {
	case socksKindDirect:
		return "direct"
	case socksKindBlock:
		return "block"
	}
	if a.exit == "" {
		return "proxy"
	}
	return "node:" + a.exit
}

// socksRoute classifies SOCKS/HTTP proxy targets using route.rules,
// route.direct, route.domestic and [lanes], which upstream socks mode ignores.
// The rules are read by readRules (same parser as TUN mode, including the
// lane-target rewrite for direct/block/proxy lanes).
type socksRoute struct {
	rules       *names.Rules
	directNets  []netip.Prefix
	lanes       map[string]string // lower-cased lane -> raw target (node name / proxy / direct / block)
	defaultExit string            // active node for nodes mode; "" for legacy exits/server
	verbose     bool
}

func newSocksRoute(doc *conf.Doc, cfgPath string) (*socksRoute, error) {
	rs, err := readRules(doc, cfgPath, true)
	if err != nil {
		return nil, err
	}
	r := &socksRoute{rules: rs.where, lanes: map[string]string{}, verbose: doc.Bool("verbose", false)}
	for k, v := range rs.lanes {
		if len(v) > 0 {
			r.lanes[strings.ToLower(k)] = strings.TrimSpace(v[0])
		}
	}
	addPrefix := func(s string) {
		s = strings.TrimSpace(s)
		if p, err := netip.ParsePrefix(s); err == nil {
			r.directNets = append(r.directNets, p.Masked())
		} else if a, err := netip.ParseAddr(s); err == nil {
			r.directNets = append(r.directNets, netip.PrefixFrom(a, a.BitLen()))
		}
	}
	if home, _ := domesticOf(doc); home != "" && home != domesticNone {
		for _, s := range domesticCIDRs(doc) {
			addPrefix(s)
		}
	}
	for _, s := range doc.Strs("route.direct") {
		addPrefix(s)
	}
	return r, nil
}

func (r *socksRoute) count() (nameRules, addrRules, directNets, lanes int) {
	return r.rules.Len(), 0, len(r.directNets), len(r.lanes)
}

func (r *socksRoute) actionFor(verdict names.Verdict, lane, why string) socksAction {
	if lane != "" {
		target, ok := r.lanes[strings.ToLower(lane)]
		if !ok {
			return socksAction{kind: socksKindBlock, lane: strings.ToLower(lane), why: "unknown lane " + lane + " (" + why + ")"}
		}
		return r.actionForTarget(target, strings.ToLower(lane), why)
	}
	switch verdict {
	case names.Direct:
		return socksAction{kind: socksKindDirect, why: why}
	case names.Block:
		return socksAction{kind: socksKindBlock, why: why}
	default:
		return socksAction{kind: socksKindNode, exit: r.defaultExit, why: why}
	}
}

func (r *socksRoute) actionForTarget(target, lane, why string) socksAction {
	t := strings.TrimSpace(target)
	switch strings.ToLower(t) {
	case "", "proxy":
		return socksAction{kind: socksKindNode, exit: r.defaultExit, lane: lane, why: why}
	case "direct":
		return socksAction{kind: socksKindDirect, lane: lane, why: why}
	case "block", "reject":
		return socksAction{kind: socksKindBlock, lane: lane, why: why}
	default:
		return socksAction{kind: socksKindNode, exit: t, lane: lane, why: why}
	}
}

// action decides where a connection to addr (host:port) goes.
func (r *socksRoute) action(addr string) socksAction {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		host = addr
	}
	host = strings.Trim(host, "[]")
	if ip, err := netip.ParseAddr(host); err == nil {
		ip = ip.Unmap()
		if rule := r.rules.Net(ip); rule != nil {
			return r.actionFor(rule.Verdict, rule.Lane, rule.Text)
		}
		for _, p := range r.directNets {
			if p.Contains(ip) {
				return socksAction{kind: socksKindDirect, why: "route.direct/domestic"}
			}
		}
		return socksAction{kind: socksKindNode, exit: r.defaultExit, why: "default"}
	}
	if v, rule := r.rules.Match(host); v != names.None && rule != nil {
		return r.actionFor(v, rule.Lane, rule.Text)
	}
	return socksAction{kind: socksKindNode, exit: r.defaultExit, why: "default"}
}

// dial carries a proxied connection: direct, refused, or through the node a
// lane names. via is the legacy single client's dialer (nodes mode has nil).
func (r *socksRoute) dial(ctx context.Context, network, addr string, via func(context.Context, string, string) (net.Conn, error), nodes map[string]*socksNodeClient) (net.Conn, error) {
	act := r.action(addr)
	if r.verbose {
		log.Printf("yamabiko: socks route %s -> %s (%s)", addr, act, act.why)
	}
	switch act.kind {
	case socksKindDirect:
		return (&net.Dialer{}).DialContext(ctx, network, addr)
	case socksKindBlock:
		return nil, fmt.Errorf("blocked by rule: %s", act.why)
	default:
		if act.exit == "" {
			if via != nil {
				return via(ctx, network, addr)
			}
			return nil, errors.New("no exit for the default lane")
		}
		n := nodes[act.exit]
		if n == nil {
			return nil, fmt.Errorf("exit %q is not configured", act.exit)
		}
		return n.dial(ctx, network, addr)
	}
}
