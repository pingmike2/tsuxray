// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"log"
	"net/netip"

	"github.com/AFK-in-RL/tsubasa/conf"
	"github.com/AFK-in-RL/tsubasa/netcfg"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/socks"
)

// The gateway for the devices at home ([gateway]): a device that takes this
// machine for its gateway (and, best, for its DNS server) has its traffic
// carried as this machine's own -- into the tunnel, or out directly for
// what is routed so -- and its DNS, to whatever server it was sent, answered
// by way of the names desk. Linux only (iptables). They are carried by IPv4:
// IPv6 that another router gives them, by which they would go out beside this
// machine, is kept from them as it is from this machine itself (route.ipv6).
//
//	[gateway]
//	enabled = true
//	lan = ["192.168.1.0/24"]  # by default the private networks this machine is on
func setupLANGateway(doc *conf.Doc, tunName, tunAddr string) (func(), error) {
	given, err := prefixList(doc, "gateway.lan")
	if err != nil {
		return nil, err
	}
	tunSubnet, _, _ := netcfg.TunAddrs(tunAddr) // the devices at home are carried by IPv4
	lans := netcfg.LANGatewayNets(given, socks.LocalNets(), tunSubnet.Masked())
	dns := netip.MustParseAddr("1.1.1.1")
	if servers, _ := dnsServers(doc); len(servers) > 0 {
		dns = servers[0]
	}
	undo, err := netcfg.SetupLANGateway(lans, tunName, dns)
	if err != nil {
		return nil, err
	}
	log.Printf("yamabiko: gateway for %v: devices that use this machine as their gateway go the way its own traffic goes; their DNS goes to %v, through the names desk", lans, dns)
	if ipv6, _ := parseRouteIPv6(doc.Str("route.ipv6", "")); ipv6 == routeIPv6Direct {
		return undo, nil
	}
	end := netcfg.OnlyLANGateway(lans, tunSubnet.Addr())
	return func() { end(); undo() }, nil
}
