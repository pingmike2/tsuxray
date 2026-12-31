package yamabiko

import (
	"net/netip"
	"testing"

	"github.com/pingmike2/tsuxray/ios/core/yamabiko/flows"
)

// TsuXray local patch: lanes sharing one exit client each report only
// their own connections, not the client's total on every lane.
func TestLaneConnectionCounts(t *testing.T) {
	l := &liveClient{view: newFlowsView()}
	open := func(src, dst string, way flows.Way) {
		l.view.book.Open(false, netip.MustParseAddrPort(src), netip.MustParseAddrPort(dst), "", way)
	}
	open("10.9.0.2:40001", "198.51.100.9:443", flows.Way{Exit: "away", Lane: "g1"})
	open("10.9.0.2:40002", "198.51.100.10:443", flows.Way{Exit: "away", Lane: "g1"})
	open("10.9.0.2:40003", "203.0.113.9:443", flows.Way{Exit: "away", Lane: "g2"})
	open("10.9.0.2:40004", "203.0.113.20:443", flows.Way{Exit: "away", Lane: "g2"})
	open("10.9.0.2:40005", "192.0.2.9:443", flows.Way{Exit: "away"})             // default lane
	open("10.9.0.2:40006", "198.51.100.53:53", flows.Way{Exit: "away", Lane: "g1"}) // DNS: not counted

	counts := l.laneConnectionCounts()
	if counts["g1"] != 2 || counts["g2"] != 2 || len(counts) != 2 {
		t.Errorf("counts = %v, want g1=2 g2=2 only", counts)
	}
}
