// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"errors"
	"net"
	"strings"

	"github.com/AFK-in-RL/tsubasa/conf"
)

// RunProxy runs the proxy mode of a configuration given as text: what the
// command does for a file that sets socks-listen. A tunnel to the exit, and a
// SOCKS5/HTTP proxy on the address the configuration names that sends what
// it is given through it. No adapter is opened, no route or setting of the
// system changed, and no rights beyond opening sockets are needed: this is
// the part of the client a program on a phone can run inside itself.
//
// It returns when ctx is done (nil) or when the proxy cannot start or go on
// (the reason). ready, when not nil, is called once the proxy is listening,
// with its address. Messages go to the standard logger, as the command's do.
//
// The configuration is the command's, with these limits: it must set
// socks-listen and name its exit under exits (nodes are not taken yet), the
// keys of the proxy for other devices are read once (there is no file to
// watch), and the password comes from the text or from TSUBASA_PASSWORD.
func RunProxy(ctx context.Context, config []byte, ready func(listening net.Addr)) error {
	doc, err := conf.Parse(config)
	if err != nil {
		return err
	}
	listen := proxyListen(doc)
	if listen == "" {
		return errors.New("the configuration sets no socks-listen: only the proxy mode runs this way")
	}
	pre, err := prepare(doc, false)
	if err != nil {
		return err
	}
	return runSocksMode(ctx, doc, pre.cfg, pre.addrs, pre.exitNames, listen, "", ready)
}

// proxyListen is where yamabiko listens as a proxy, and empty when it is a
// network adapter. mode says which of the two it is, and what is set for the
// other waits; without it an address in socks-listen makes a proxy.
func proxyListen(d *conf.Doc) string {
	if d.Str("mode", "") == "adapter" {
		return ""
	}
	return strings.TrimSpace(d.Str("socks-listen", ""))
}
