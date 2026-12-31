// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package mobile

import (
	"errors"
	"net/netip"
	"os"
	"slices"
	"strings"
	"sync"
	"sync/atomic"

	"golang.org/x/sys/unix"

	"github.com/AFK-in-RL/tsubasa/netcfg"
	"github.com/AFK-in-RL/tsubasa/relay"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/approute"
	"github.com/pingmike2/tsuxray/ios/core/yamabiko/yamabiko"
)

// The adapter of Android's VPN service is a file. The service has it from the system once StartTunnel
// has said what the adapter is to have, and another in its place when that changes: each is given to
// AttachTun, and its packets are read and written here, with none handed over by the service.

// tunFile is that adapter as yamabiko.RunTunnel reads and writes it.
type tunFile struct {
	f     atomic.Pointer[os.File]      // nil until there is one
	clear atomic.Pointer[[]netip.Addr] // resolvers that have no TLS
	mu    sync.Mutex
	news  *sync.Cond // f is another, or it is over
	over  bool
	buf   [65535]byte
}

// attached is that of the tunnel begun last.
var attached atomic.Pointer[tunFile]

func device(*flowDevice) relay.PacketIO {
	t := new(tunFile)
	t.news = sync.NewCond(&t.mu)
	attached.Store(t)
	return t
}

// AttachTun has the tunnel that runs go by the adapter at fd, in place of the one that it had. The
// file is this package's from now on: the adapter goes when the tunnel ends.
//
// clear is the resolvers, with commas between, that are to be asked in the clear alone. A phone left to
// itself asks by TLS whichever has that ("private DNS"), and the names desk, which reads the questions, hears
// none of them then: these have not.
func AttachTun(fd int, clear string) error {
	if err := unix.SetNonblock(fd, true); err != nil { // a read that waits would hold a thread, and no end reach it
		_ = unix.Close(fd)
		return err
	}
	var plain []netip.Addr
	for s := range strings.SplitSeq(clear, ",") {
		if a, err := netip.ParseAddr(s); err == nil {
			plain = append(plain, a)
		}
	}
	f, t := os.NewFile(uintptr(fd), "tun"), attached.Load()
	if t == nil || !t.hotplug(f, plain) {
		_ = f.Close()
		return errors.New("no tunnel is running")
	}
	return nil
}

// hotplug puts f in the place of the one there is, unless it is over.
func (t *tunFile) hotplug(f *os.File, clear []netip.Addr) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.over {
		return false
	}
	t.clear.Store(&clear)
	if was := t.f.Swap(f); was != nil {
		_ = was.Close()
	}
	t.news.Broadcast()
	return true
}

// stall waits until there is another than f; nil: the tunnel is over.
func (t *tunFile) stall(f *os.File) *os.File {
	t.mu.Lock()
	defer t.mu.Unlock()
	for !t.over && t.f.Load() == f {
		t.news.Wait()
	}
	if t.over {
		return nil
	}
	return t.f.Load()
}

func (t *tunFile) ReadPacket() ([]byte, error) {
	f := t.stall(nil)
	if f == nil {
		return nil, relay.ErrNoPacket
	}
	n, err := f.Read(t.buf[:])
	if err != nil { // the system has taken it back, for another or for good: of that the service hears
		t.stall(f)
		return nil, relay.ErrNoPacket
	}
	p := t.buf[:n]
	if k, _, ok := approute.FlowOf(p); ok && (k.Dst.Port() == 853 || k.UDP && k.Dst.Port() == 443) && slices.Contains(*t.clear.Load(), k.Dst.Addr()) {
		_ = t.WritePacket(yamabiko.Refusal(p))
		return nil, relay.ErrNoPacket
	}
	return p, nil
}

func (t *tunFile) WritePacket(p []byte) error {
	if f := t.f.Load(); f != nil && len(p) > 0 {
		_, _ = f.Write(p) // one that the system does not take is lost, as on a line
	}
	return nil
}

// WakeRead is the end of the tunnel, and so of the adapter.
func (t *tunFile) WakeRead() { _ = t.Close() }

func (t *tunFile) Close() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.over = true
	t.news.Broadcast()
	if f := t.f.Swap(nil); f != nil {
		return f.Close()
	}
	return nil
}

// AwaitEnd returns when the tunnel that runs has ended, and says why if it did by itself.
func AwaitEnd() string {
	tunnel.Lock()
	done := tunnel.done
	tunnel.Unlock()
	if done != nil {
		<-done
	}
	return TunnelLastError()
}

// NetworkChanged says that the phone goes out by another network, or by another address of the one that it has: the
// system tells the application that, and nobody else in it.
func NetworkChanged() { netcfg.Changed() }
