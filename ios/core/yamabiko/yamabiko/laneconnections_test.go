package yamabiko

import (
	"net/netip"
	"testing"
	"time"

	"github.com/pingmike2/tsuxray/ios/core/yamabiko/flows"
)

// TsuXray local patch: lanes sharing one exit client each report only
// their own connections, not the client's total on every lane.
func TestLaneConnectionCounts(t *testing.T) {
	now := time.Now()
	packet := func(dst string, closing bool) (muxFlow, *muxEntry) {
		return muxFlow{proto: 6,
				src: netip.MustParseAddrPort("10.9.0.2:40000"),
				dst: netip.MustParseAddrPort(dst)},
			&muxEntry{port: &tunPort{}, last: now, began: now, closing: closing}
	}
	k1, e1 := packet("198.51.100.9:443", false)  // g1 by cidr
	k2, e2 := packet("198.51.100.10:443", false) // g1 by cidr
	k3, e3 := packet("203.0.113.9:443", false)   // g2 by cidr
	k4, e4 := packet("192.0.2.9:443", false)     // default lane
	k5, e5 := packet("198.51.100.53:53", false)  // DNS: not counted
	k6, e6 := packet("203.0.113.10:443", true)   // closing: not counted
	l := &liveClient{
		mux:  &tunMux{flows: map[muxFlow]*muxEntry{k1: e1, k2: e2, k3: e3, k4: e4, k5: e5, k6: e6}},
		view: newFlowsView(),
	}
	l.routing.Store(&laneRouting{nets: []laneNet{
		{netip.MustParsePrefix("198.51.100.0/24"), "g1"},
		{netip.MustParsePrefix("203.0.113.0/24"), "g2"},
	}})
	// One stream connection on g2, one on the default lane.
	s1 := l.view.book.Open(false, netip.MustParseAddrPort("10.9.0.2:40001"),
		netip.MustParseAddrPort("203.0.113.20:443"), "")
	s1.GoesBy(flows.Way{Exit: "away", Lane: "g2"})
	s2 := l.view.book.Open(false, netip.MustParseAddrPort("10.9.0.2:40002"),
		netip.MustParseAddrPort("192.0.2.20:443"), "")
	s2.GoesBy(flows.Way{Exit: "away"})

	counts := l.laneConnectionCounts()
	if counts["g1"] != 2 || counts["g2"] != 2 || len(counts) != 2 {
		t.Errorf("counts = %v, want g1=2 g2=2 only", counts)
	}
}
