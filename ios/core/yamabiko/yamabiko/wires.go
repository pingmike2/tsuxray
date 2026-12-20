// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"time"

	"github.com/AFK-in-RL/tsubasa/relay"
)

const wireWait = 2 * time.Second

// waitWires waits, once the clients' context is done, for their wires to
// close, at most wireWait: a fake-TCP wire on Linux takes its firewall rule
// away as it closes, and a process that ends first leaves the rule behind.
func waitWires(ts ...relay.Transport) {
	end := time.After(wireWait)
	for _, t := range ts {
		w, ok := t.(interface{ WireClosed() <-chan struct{} })
		if !ok {
			continue
		}
		if ch := w.WireClosed(); ch != nil {
			select {
			case <-ch:
			case <-end:
				return
			}
		}
	}
}

// transports is every client the tunnel has: the lanes', and those
// finishing their connections.
func (l *liveClient) transports() []relay.Transport {
	l.mu.Lock()
	defer l.mu.Unlock()
	var out []relay.Transport
	for _, r := range l.at {
		if r != nil {
			out = append(out, r.t)
		}
	}
	for _, r := range l.old {
		out = append(out, r.t)
	}
	return out
}
