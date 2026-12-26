//go:build !darwin && !ios

package tsuxray

import "time"

// Host/test fallback: no kqueue, just sleep out the wait.
func waitReadable(fd int, timeout time.Duration) bool {
	time.Sleep(timeout)
	return false
}
