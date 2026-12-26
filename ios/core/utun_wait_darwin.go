//go:build darwin || ios

package tsuxray

import (
	"time"

	"golang.org/x/sys/unix"
)

// waitReadable blocks until fd is readable or timeout passes, in the kernel
// (kqueue), instead of polling with Sleep. The old 2ms poll woke the
// extension ~500x/s forever, idle included -- the single largest idle
// wakeup source. Returns false on timeout or error; caller re-checks
// closed and retries the read either way.
func waitReadable(fd int, timeout time.Duration) bool {
	kq, err := unix.Kqueue()
	if err != nil {
		time.Sleep(timeout)
		return false
	}
	defer unix.Close(kq)
	ev := unix.Kevent_t{
		Ident:  uint64(fd),
		Filter: unix.EVFILT_READ,
		Flags:  unix.EV_ADD | unix.EV_ONESHOT,
	}
	ts := unix.NsecToTimespec(timeout.Nanoseconds())
	n, err := unix.Kevent(kq, []unix.Kevent_t{ev}, []unix.Kevent_t{{}}, &ts)
	return err == nil && n > 0
}
