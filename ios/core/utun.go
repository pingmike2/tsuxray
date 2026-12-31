package tsuxray

import (
	"encoding/binary"
	"errors"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/AFK-in-RL/tsubasa/relay"
)

// The two address families an utun socket prefixes every packet with, as
// Darwin numbers them. Not syscall.AF_INET6: on Linux that is 10, and the
// adapter on a phone wants 30.
const (
	utunAFInet  = 2
	utunAFInet6 = 30
)

// utunDevice reads and writes the system's adapter by its own file
// descriptor.
//
// On iOS the packet tunnel extension's adapter is a utun control socket in the
// extension's process (see Tunnel/tunfd.c). Every read and write carries a
// four byte address family in front of the IP packet: AF_INET or AF_INET6, in
// network order.
//
// The descriptor is read with a deadline rather than a blocking Read: a
// blocking Read on a descriptor handed over this way cannot be interrupted by
// Close, so stopping the tunnel would leave the reader goroutine behind for
// good.
type utunDevice struct {
	mu     sync.Mutex
	fd     int
	closed bool
	// 数据面计数：从适配器读了多少包（进核心）、往适配器写了多少包（出核心）。
	// 不通的时候靠它分清「一个包没读到」还是「读到了发不出去」。
	read     int64
	wrote    int64
	readErr  string
	writeErr string
}

func newUtunDevice(fd int) (*utunDevice, error) {
	if fd < 0 {
		return nil, errors.New("no adapter descriptor was given")
	}
	// Non-blocking so a read can time out instead of parking forever.
	if err := syscall.SetNonblock(fd, true); err != nil {
		return nil, err
	}
	return &utunDevice{fd: fd}, nil
}

// ReadPacket reads one IP packet out of the adapter, without the prefix.
func (d *utunDevice) ReadPacket() ([]byte, error) {
	d.mu.Lock()
	closed, fd := d.closed, d.fd
	d.mu.Unlock()
	if closed {
		return nil, errors.New("adapter closed")
	}

	buf := make([]byte, 65536)
	deadline := time.Now().Add(time.Second)
	for {
		n, err := syscall.Read(fd, buf)
		if err == nil && n > 0 {
			if n <= 4 {
				return nil, relay.ErrNoPacket
			}
			pkt := make([]byte, n-4)
			copy(pkt, buf[4:n])
			atomic.AddInt64(&d.read, 1)
			return pkt, nil
		}
		if err != nil && !errors.Is(err, syscall.EAGAIN) && !errors.Is(err, syscall.EWOULDBLOCK) {
			d.mu.Lock()
			if d.readErr == "" {
				d.readErr = err.Error()
			}
			d.mu.Unlock()
			return nil, err
		}
		d.mu.Lock()
		closed = d.closed
		d.mu.Unlock()
		if closed {
			return nil, errors.New("adapter closed")
		}
		if time.Now().After(deadline) {
			return nil, relay.ErrNoPacket
		}
		// Block in the kernel until a packet lands (kqueue), not a 2ms
		// poll: that was ~500 wakeups/s even fully idle.
		waitReadable(fd, time.Until(deadline))
	}
}

// WritePacket gives the adapter one IP packet, with the prefix it wants.
func (d *utunDevice) WritePacket(pkt []byte) error {
	if len(pkt) == 0 {
		return nil
	}
	d.mu.Lock()
	closed, fd := d.closed, d.fd
	d.mu.Unlock()
	if closed {
		return errors.New("adapter closed")
	}

	out := make([]byte, len(pkt)+4)
	af := uint32(utunAFInet)
	if pkt[0]>>4 == 6 {
		af = utunAFInet6
	}
	binary.BigEndian.PutUint32(out[:4], af)
	copy(out[4:], pkt)
	for {
		_, err := syscall.Write(fd, out)
		if err == nil {
			atomic.AddInt64(&d.wrote, 1)
			return nil
		}
		if errors.Is(err, syscall.EAGAIN) || errors.Is(err, syscall.EWOULDBLOCK) {
			time.Sleep(time.Millisecond)
			continue
		}
		d.mu.Lock()
		if d.writeErr == "" {
			d.writeErr = err.Error()
		}
		d.mu.Unlock()
		return err
	}
}

// Close stops the reader. The descriptor is the system's own (not a dup), so
// it is left open: closing it would tear the tunnel down.
func (d *utunDevice) Close() error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.closed {
		return nil
	}
	d.closed = true
	// 不再关掉这个描述符：它是系统 session 的 fd（没 dup），关掉会让隧道当场断。
	// 读循环会因 closed 标记退出，轮询里的 Read 自然停下。
	return nil
}

func (d *utunDevice) isClosed() bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.closed
}

// counters reports the data plane so far: packets read from the adapter into
// the core, packets written out to it, and the first error of each kind.
func (d *utunDevice) counters() (read, wrote int64, readErr, writeErr string) {
	d.mu.Lock()
	re, we := d.readErr, d.writeErr
	d.mu.Unlock()
	return atomic.LoadInt64(&d.read), atomic.LoadInt64(&d.wrote), re, we
}

// flowAdapter presents the utun device as yamabiko's PacketFlow (which has no
// error return).
type flowAdapter struct{ d *utunDevice }

func (a flowAdapter) WritePacket(pkt []byte) { _ = a.d.WritePacket(pkt) }

// ChangeSettings is 313's PacketFlow addition: the core asks for the adapter
// settings to be replaced (exit chosen where there was none, or mesh peers
// changed). This app always starts with an exit and writes no [mesh] config,
// so it should never fire; log it instead of silently pretending, so a trace
// shows it if a future config enables mesh (then Swift must apply it via
// setTunnelNetworkSettings).
func (a flowAdapter) ChangeSettings(settings string) {
	Trace("go: ChangeSettings ignored (no mesh / exit always set): " + settings)
}

// MemoryLeft is yamabiko 313.70+'s PacketFlow addition: how many more bytes
// the system lets this extension take.
func (a flowAdapter) MemoryLeft() int64 { return availableMemory() }

// hold keeps the descriptor alive for the life of the process: the tunnel
// owns it now, and the Go runtime should not be given it to close.
var _ = os.Stderr
