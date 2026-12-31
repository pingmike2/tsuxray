// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//go:build !android

package mobile

import "github.com/AFK-in-RL/tsubasa/relay"

// device is the adapter as the tunnel reads and writes it: d, which is handed each packet.
func device(d *flowDevice) relay.PacketIO { return d }
