package tsuxray

import (
	"encoding/binary"
	"errors"
	"os"
	"sync"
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
	deadline := time.Now().Add(200 * time.Millisecond)
	for {
		n, err := syscall.Read(fd, buf)
		if err == nil && n > 0 {
			if n <= 4 {
				return nil, relay.ErrNoPacket
			}
			pkt := make([]byte, n-4)
			copy(pkt, buf[4:n])
			return pkt, nil
		}
		if err != nil && !errors.Is(err, syscall.EAGAIN) && !errors.Is(err, syscall.EWOULDBLOCK) {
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
		time.Sleep(2 * time.Millisecond)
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
			return nil
		}
		if errors.Is(err, syscall.EAGAIN) || errors.Is(err, syscall.EWOULDBLOCK) {
			time.Sleep(time.Millisecond)
			continue
		}
		return err
	}
}

// Close stops the reader and closes our own descriptor. The one handed in is a
// dup of the system's (see the extension), so closing it is ours to do — the
// adapter itself belongs to the system's session and stays up.
func (d *utunDevice) Close() error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.closed {
		return nil
	}
	d.closed = true
	return syscall.Close(d.fd)
}

// flowAdapter presents the utun device as yamabiko's PacketFlow (which has no
// error return).
type flowAdapter struct{ d *utunDevice }

func (a flowAdapter) WritePacket(pkt []byte) { _ = a.d.WritePacket(pkt) }

// hold keeps the descriptor alive for the life of the process: the tunnel
// owns it now, and the Go runtime should not be given it to close.
var _ = os.Stderr
