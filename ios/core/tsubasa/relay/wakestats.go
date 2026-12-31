// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package relay

import "sync/atomic"

// Wake counters (TsuXray local patch, not upstream): how often the client's
// tend loop wakes and what it sends, so idle battery cost can be measured
// on device instead of guessed. 312 replaced the old ack/FEC ticker loops
// with one Alarm-driven tend goroutine (tend.go) plus rest/KeepOpen, so
// AckTicks counts tend rounds and FecTicks asker rounds; the field names
// stay as build25's status consumers expect. Counts are process-wide,
// across every client (lanes included).
var (
	wakeAckTicks  atomic.Uint64
	wakeFecTicks  atomic.Uint64
	wakeProbePkts atomic.Uint64
	wakeTellPkts  atomic.Uint64
)

// WakeStats is a snapshot of the timer-loop wake counters.
type WakeStats struct {
	AckTicks  uint64 `json:"ack_ticks"`
	FecTicks  uint64 `json:"fec_ticks"`
	ProbePkts uint64 `json:"probe_pkts"`
	TellPkts  uint64 `json:"tell_pkts"`
}

// WakeStatsSnapshot returns the current wake counters.
func WakeStatsSnapshot() WakeStats {
	return WakeStats{
		AckTicks:  wakeAckTicks.Load(),
		FecTicks:  wakeFecTicks.Load(),
		ProbePkts: wakeProbePkts.Load(),
		TellPkts:  wakeTellPkts.Load(),
	}
}
