package tsuxray

import (
	"encoding/binary"
	"errors"
	"io"
	"os"
	"sync"

	"github.com/AFK-in-RL/tsubasa/relay"
)

// utunDevice reads and writes the system's adapter by its own file descriptor.
//
// On iOS the packet tunnel extension's adapter is a utun control socket in the
// extension's process (see Tunnel/tunfd.c). Every read and write carries a
// four byte address family in front of the IP packet: AF_INET (2) or
// AF_INET6 (30), in network order. The system writes that prefix; the program
// has to write it too.
//
// Handing the descriptor to Go and letting it read and write here costs far
// less than bouncing every packet across the gomobile boundary into Swift and
// back, which is what the adapter callback did.
type utunDevice struct {
	mu     sync.Mutex
	f      *os.File
	closed bool
	buf    []byte
}

func newUtunDevice(fd int) (*utunDevice, error) {
	if fd < 0 {
		return nil, errors.New("no adapter descriptor was given")
	}
	// Own the descriptor; it must not be closed twice (Swift still holds it
	// for the Xray branch, which never runs beside this one).
	return &utunDevice{f: os.NewFile(uintptr(fd), "utun"), buf: make([]byte, 0, 65536)}, nil
}

// ReadPacket reads one IP packet out of the adapter, without the prefix.
func (d *utunDevice) ReadPacket() ([]byte, error) {
	d.mu.Lock()
	if d.closed {
		d.mu.Unlock()
		return nil, errors.New("adapter closed")
	}
	f := d.f
	d.mu.Unlock()

	if cap(d.buf) < 65536 {
		d.buf = make([]byte, 0, 65536)
	}
	buf := d.buf[:65536]
	n, err := f.Read(buf)
	if err != nil {
		if errors.Is(err, io.EOF) {
			return nil, err
		}
		return nil, err
	}
	if n <= 4 {
		return nil, relay.ErrNoPacket
	}
	pkt := make([]byte, n-4)
	copy(pkt, buf[4:n])
	return pkt, nil
}

// WritePacket gives the adapter one IP packet, with the prefix it wants.
func (d *utunDevice) WritePacket(pkt []byte) error {
	if len(pkt) == 0 {
		return nil
	}
	d.mu.Lock()
	if d.closed {
		d.mu.Unlock()
		return errors.New("adapter closed")
	}
	f := d.f
	d.mu.Unlock()

	out := make([]byte, len(pkt)+4)
	var af uint32
	switch pkt[0] >> 4 {
	case 6:
		// Darwin 上 AF_INET6 是 30（Linux 是 10）。utun 只认 Darwin 的值，
		// 这里必须写死，不能用 syscall 常量（交叉编译目标不同值也不同）。
		af = 30
	default:
		af = 2
	}
	binary.BigEndian.PutUint32(out[:4], af)
	copy(out[4:], pkt)
	_, err := f.Write(out)
	return err
}

func (d *utunDevice) Close() error {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.closed {
		return nil
	}
	d.closed = true
	return d.f.Close()
}

// flowAdapter presents the utun device as yamabiko's PacketFlow (which has no
// error return) while keeping the error-reporting PacketIO for the core.
type flowAdapter struct{ d *utunDevice }

func (a flowAdapter) WritePacket(pkt []byte) { _ = a.d.WritePacket(pkt) }
