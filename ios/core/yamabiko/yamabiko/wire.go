// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"fmt"
	"log"
	"net"
	"net/netip"
	"runtime"
	"syscall"

	"github.com/AFK-in-RL/tsubasa/netcfg"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/netstack"
)

// The wire and the tunnel.
//
// With the adapter up, the host's traffic is routed into the tunnel, and the
// packets the tunnel itself sends to its server must not be: a session whose
// wire rides inside the tunnel rides on another session, or on itself. The
// first session's socket is opened before the routes change and is safe. The
// sockets opened later are not: a move to another exit or node, a reconnect
// after silence, the further paths of a session.
//
// Two things keep those outside. The split routes hold a route for every
// server by the physical gateway (netcfg.SetupSplitRoutes); and, on Windows,
// each socket is bound to the interface the system would send by if the
// adapter were not there (wireControl), so that the wire does not depend on
// those routes having taken. wireOutside checks the result before a move.

// wireControl is the net.Dialer.Control for the sockets a client opens to its
// server while the adapter tunName carries the host's traffic. On Windows it
// binds each to the way out that leaves the adapter aside; elsewhere it is
// nil, and the routes decide.
func wireControl(tunName string) func(network, address string, c syscall.RawConn) error {
	if netstack.BindControl(1, "") == nil {
		return nil // no binding on this system
	}
	if netcfg.InterfaceOutside(tunName, "192.0.2.1") == 0 && netcfg.InterfaceOutside(tunName, "2001:db8::1") == 0 {
		return nil // this system does not say which way is out (only Windows does, for now)
	}
	return func(network, address string, c syscall.RawConn) error {
		idx := netcfg.InterfaceOutside(tunName, address)
		if idx == 0 {
			return nil // no way out known for this address: as the table has it
		}
		return netstack.BindControl(idx, "")(network, address, c) // Windows goes by the index alone
	}
}

// waitForNetwork waits until this machine has a way out beside the adapter:
// a service is started with the system, before there is one. Where the system
// does not say (only Windows does, for now) it returns at once.
func waitForNetwork(ctx context.Context, tunName string) error {
	if runtime.GOOS != "windows" {
		return nil
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	changes := netcfg.Changes(ctx)
	for said := false; netcfg.InterfaceOutside(tunName, "192.0.2.1") == 0 && netcfg.InterfaceOutside(tunName, "2001:db8::1") == 0; said = true {
		if !said {
			log.Print("yamabiko: this machine has no way out yet; waiting for the network")
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-changes:
		}
	}
	return nil
}

// probeControl is wireControl in a run that has the adapter, and nil in one
// that has none. The checks of exits and nodes (GET /nodes) open their
// sockets through it, as the client opens its own: a check then measures the
// way to a node, not the way through the tunnel and on to it.
var probeControl func(network, address string, c syscall.RawConn) error

// wireOutside reports an error if a socket opened to server as the client
// opens its own would leave by an address of the adapter tunName: the wire
// would then ride in the tunnel. No packet is sent.
func wireOutside(control func(network, address string, c syscall.RawConn) error, server *net.UDPAddr, tunName string) error {
	d := net.Dialer{Control: control}
	c, err := d.Dial("udp", server.String())
	if err != nil {
		return nil // nothing learnt; the handshake will say what is wrong
	}
	defer c.Close()
	ua, ok := c.LocalAddr().(*net.UDPAddr)
	if !ok {
		return nil
	}
	local, ok := netip.AddrFromSlice(ua.IP)
	if !ok {
		return nil
	}
	if onInterface(tunName, local.Unmap().WithZone("")) {
		return fmt.Errorf("the way to %v leads into the tunnel itself (a socket to it leaves from %v, an address of %s): the route that keeps it outside is not in effect", server, local.Unmap(), tunName)
	}
	return nil
}

// onInterface reports whether a is one of the addresses of the interface name.
func onInterface(name string, a netip.Addr) bool {
	ifc, err := net.InterfaceByName(name)
	if err != nil {
		return false
	}
	addrs, _ := ifc.Addrs()
	for _, x := range addrs {
		if n, ok := x.(*net.IPNet); ok {
			if ip, ok := netip.AddrFromSlice(n.IP); ok && ip.Unmap() == a {
				return true
			}
		}
	}
	return false
}

// logWirePath says, once the split routes are up, which way a new socket to
// server would go: by the routes alone, and as the client opens it.
func logWirePath(control func(network, address string, c syscall.RawConn) error, server *net.UDPAddr, tun string) {
	byRoutes := wireOutside(nil, server, tun)
	asOpened := wireOutside(control, server, tun)
	switch {
	case asOpened != nil:
		log.Printf("yamabiko: WARNING: %v; a reconnect or a move would not get out", asOpened)
	case byRoutes != nil:
		log.Printf("yamabiko: the routes alone would send new sockets to %v into the tunnel; they are bound to the physical interface instead", server)
	}
}
