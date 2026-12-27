// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"net/netip"
	"os"
	"strings"
	"time"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/tsubasa/subscribe"
)

// firstConfig writes the configuration of a first start to path (FirstConfig). A file
// that is there stays as it is.
func firstConfig(ctx context.Context, path, pasted, home string) error {
	if _, err := os.Lstat(path); err == nil {
		return fmt.Errorf("%s is there already", path)
	}
	text, err := FirstConfig(ctx, pasted, home, serviceControl)
	if err != nil {
		return err
	}
	return conf.Replace(path, []byte(text), 0o600)
}

// FirstConfig is the configuration of a first start, from what was pasted: the links of
// servers, or the address of a subscription; or nothing, for a machine that is to have
// no exit. home is the country whose networks stay outside the tunnel, and control what
// the control plane listens at, "" for nothing.
func FirstConfig(ctx context.Context, pasted, home, control string) (string, error) {
	d, err := conf.Parse(nil)
	if err != nil {
		return "", err
	}
	pasted = strings.TrimSpace(pasted)
	var nodes []subscribe.Node
	var f cfgFields
	if strings.HasPrefix(pasted, "https://") || strings.HasPrefix(pasted, "http://") {
		if nodes, err = subscribe.Fetch(ctx, pasted); err != nil {
			return "", err
		}
		f, _ = applySubscription(d, pasted, nodes, time.Now())
	} else if f = fieldsFromDoc(d); pasted != "" {
		if nodes, err = subscribe.ParseSubscription([]byte(pasted)); err != nil {
			if strings.HasPrefix(pasted, "tsubasa-") {
				return "", errors.New("an invitation is taken by a yamabiko that runs: begin without it, then give it to the panel, or to POST /mesh/join")
			}
			if !strings.Contains(pasted, "tsubasa://") {
				return "", errors.New("this is neither a server's link (tsubasa://…) nor the address of a subscription (https://…)")
			}
			return "", err
		}
		for _, n := range nodes {
			f.Nodes = append(f.Nodes, n.URI())
		}
	}
	f.TunAddr = firstTunAddr(nodes)
	f.Domestic = strings.ToLower(strings.TrimSpace(home))
	f.Control = control
	f.FECEnabled, f.FECTarget = true, 0.001
	text := composeTOML(f, "")
	made, err := conf.Parse([]byte(text))
	if err != nil {
		return "", err
	}
	if _, err := prepare(made, false); err != nil {
		return "", err
	}
	return text, nil
}

// firstTunAddr is the address in the tunnel: what a link says its holder has
// (ip=), or one in the network it says, which is else the one the instructions
// give a server. One picked is clear of the low ones, handed out by hand.
func firstTunAddr(nodes []subscribe.Node) string {
	ip := "10.9.0.0/24"
	for _, n := range nodes {
		if n.IP != "" {
			ip = n.IP
			break
		}
	}
	p, err := netip.ParsePrefix(ip)
	if err != nil || p != p.Masked() || !p.Addr().Is4() || p.Bits() < 8 || p.Bits() > 29 {
		return ip // an address, or what prepare says is wrong
	}
	size := 1 << (32 - p.Bits())
	from := min(64, size/2)
	a := p.Addr().As4()
	binary.BigEndian.PutUint32(a[:], binary.BigEndian.Uint32(a[:])+uint32(from+rand.IntN(size-1-from)))
	return netip.PrefixFrom(netip.AddrFrom4(a), p.Bits()).String()
}

// readPasted is what was pasted, given on standard input: a link has a
// password in it, and a command line is there for every program to read.
func readPasted(in io.Reader) (string, error) {
	b, err := io.ReadAll(io.LimitReader(in, 1<<20))
	return string(b), err
}
