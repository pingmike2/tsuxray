// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package socks

import (
	"bufio"
	"bytes"
	"context"
	"io"
	"net"
	"net/netip"
	"strings"
	"testing"
	"time"
)

// fakeDialer records the dialed target and returns one end of a pipe; the test
// holds the other end (peer) to verify the splice.
type fakeDialer struct {
	target chan string
	peer   chan net.Conn
}

func newFakeDialer() *fakeDialer {
	return &fakeDialer{target: make(chan string, 1), peer: make(chan net.Conn, 1)}
}
func (f *fakeDialer) DialContext(_ context.Context, _, addr string) (net.Conn, error) {
	c1, c2 := net.Pipe()
	f.target <- addr
	f.peer <- c2
	return c1, nil
}

func startServer(t *testing.T) (addr string, fd *fakeDialer, cancel func()) {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	fd = newFakeDialer()
	ctx, c := context.WithCancel(context.Background())
	go func() { _ = NewServer(ln, fd).Run(ctx) }()
	return ln.Addr().String(), fd, func() { c(); ln.Close() }
}

// checkSplice verifies bytes flow both ways between the proxied client conn and
// the dialer's peer.
func checkSplice(t *testing.T, c net.Conn, peer net.Conn) {
	t.Helper()
	go func() { _, _ = c.Write([]byte("ping")) }()
	buf := make([]byte, 4)
	if _, err := io.ReadFull(peer, buf); err != nil || string(buf) != "ping" {
		t.Errorf("client->target = %q err=%v", buf, err)
	}
	go func() { _, _ = peer.Write([]byte("pong")) }()
	if _, err := io.ReadFull(c, buf); err != nil || string(buf) != "pong" {
		t.Errorf("target->client = %q err=%v", buf, err)
	}
}

func TestSocks5ConnectDomain(t *testing.T) {
	addr, fd, cancel := startServer(t)
	defer cancel()
	c, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()

	// Greeting: ver5, 1 method (no-auth).
	if _, err := c.Write([]byte{0x05, 0x01, 0x00}); err != nil {
		t.Fatal(err)
	}
	rep := make([]byte, 2)
	if _, err := io.ReadFull(c, rep); err != nil || rep[0] != 5 || rep[1] != 0 {
		t.Fatalf("method reply = %v err=%v", rep, err)
	}
	// CONNECT example.com:443 (atyp=3 domain).
	host := "example.com"
	req := []byte{0x05, 0x01, 0x00, 0x03, byte(len(host))}
	req = append(req, host...)
	req = append(req, 0x01, 0xBB) // port 443
	if _, err := c.Write(req); err != nil {
		t.Fatal(err)
	}
	if got := <-fd.target; got != "example.com:443" {
		t.Errorf("dialed %q, want example.com:443", got)
	}
	peer := <-fd.peer
	defer peer.Close()
	reply := make([]byte, 10)
	if _, err := io.ReadFull(c, reply); err != nil || reply[1] != 0 {
		t.Fatalf("connect reply = %v err=%v", reply, err)
	}
	checkSplice(t, c, peer)
}

func TestSocks5ConnectIPv4(t *testing.T) {
	addr, fd, cancel := startServer(t)
	defer cancel()
	c, _ := net.Dial("tcp", addr)
	defer c.Close()
	_, _ = c.Write([]byte{0x05, 0x01, 0x00})
	_, _ = io.ReadFull(c, make([]byte, 2))
	// CONNECT 1.2.3.4:80 (atyp=1 IPv4).
	_, _ = c.Write([]byte{0x05, 0x01, 0x00, 0x01, 1, 2, 3, 4, 0x00, 0x50})
	if got := <-fd.target; got != "1.2.3.4:80" {
		t.Errorf("dialed %q, want 1.2.3.4:80", got)
	}
	<-fd.peer
	if _, err := io.ReadFull(c, make([]byte, 10)); err != nil {
		t.Fatal(err)
	}
}

func TestSocks5RejectsUnsupportedAuthMethod(t *testing.T) {
	addr, fd, cancel := startServer(t)
	defer cancel()
	c, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if _, err := c.Write([]byte{0x05, 0x01, 0x01}); err != nil { // GSSAPI only
		t.Fatal(err)
	}
	rep := make([]byte, 2)
	if _, err := io.ReadFull(c, rep); err != nil {
		t.Fatal(err)
	}
	if rep[0] != 0x05 || rep[1] != 0xFF {
		t.Fatalf("method reply = %v, want [5 255]", rep)
	}
	select {
	case target := <-fd.target:
		t.Fatalf("server dialed target despite unsupported auth: %s", target)
	case <-time.After(100 * time.Millisecond):
	}
}

func TestSocks5RejectsZeroPort(t *testing.T) {
	addr, fd, cancel := startServer(t)
	defer cancel()
	c, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_, _ = c.Write([]byte{0x05, 0x01, 0x00})
	_, _ = io.ReadFull(c, make([]byte, 2))
	_, _ = c.Write([]byte{0x05, 0x01, 0x00, 0x01, 1, 2, 3, 4, 0, 0})
	reply := make([]byte, 10)
	if _, err := io.ReadFull(c, reply); err != nil || reply[1] == 0 {
		t.Fatalf("zero-port reply = %v err=%v", reply, err)
	}
	select {
	case target := <-fd.target:
		t.Fatalf("dialed invalid zero-port target %q", target)
	case <-time.After(100 * time.Millisecond):
	}
}

func TestHTTPConnect(t *testing.T) {
	addr, fd, cancel := startServer(t)
	defer cancel()
	c, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if _, err := c.Write([]byte("CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n")); err != nil {
		t.Fatal(err)
	}
	if got := <-fd.target; got != "example.com:443" {
		t.Errorf("dialed %q, want example.com:443", got)
	}
	peer := <-fd.peer
	defer peer.Close()
	br := bufio.NewReader(c)
	status, err := br.ReadString('\n')
	if err != nil || !bytes.Contains([]byte(status), []byte("200")) {
		t.Fatalf("status = %q err=%v", status, err)
	}
	// drain the blank line
	_, _ = br.ReadString('\n')
	checkSplice(t, connReader{br, c}, peer)
}

// connReader adapts a bufio.Reader + conn to net.Conn for checkSplice.
type connReader struct {
	r *bufio.Reader
	net.Conn
}

func (cr connReader) Read(p []byte) (int, error) { return cr.r.Read(p) }

func TestNonConnectHTTP(t *testing.T) {
	addr, _, cancel := startServer(t)
	defer cancel()
	c, _ := net.Dial("tcp", addr)
	defer c.Close()
	_, _ = c.Write([]byte("GET http://example.com/ HTTP/1.1\r\nHost: example.com\r\n\r\n"))
	_ = c.SetReadDeadline(time.Now().Add(time.Second))
	buf := make([]byte, 64)
	n, _ := c.Read(buf)
	if !bytes.Contains(buf[:n], []byte("501")) {
		t.Errorf("non-CONNECT should get 501, got %q", buf[:n])
	}
}

func TestHTTPConnectRejectsMalformedTarget(t *testing.T) {
	addr, fd, cancel := startServer(t)
	defer cancel()
	c, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_, _ = c.Write([]byte("CONNECT example.com:0 HTTP/1.1\r\n\r\n"))
	_ = c.SetReadDeadline(time.Now().Add(time.Second))
	buf := make([]byte, 64)
	n, err := c.Read(buf)
	if err != nil || !bytes.Contains(buf[:n], []byte("400")) {
		t.Fatalf("malformed target response = %q err=%v", buf[:n], err)
	}
	select {
	case target := <-fd.target:
		t.Fatalf("dialed malformed target %q", target)
	case <-time.After(100 * time.Millisecond):
	}
}

type testAddr string

func (a testAddr) Network() string { return "test" }
func (a testAddr) String() string  { return string(a) }

func TestPeerAddressesThatAreNotTCPAreTurnedAway(t *testing.T) {
	s := &Server{localNets: func() []netip.Prefix { return nil }}
	if ok, _ := s.admitted(peerIP(testAddr("127.0.0.1:1"))); ok {
		t.Fatal("a non-TCP remote address was admitted")
	}
	if ok, _ := s.admitted(peerIP(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 1})); !ok {
		t.Fatal("IPv4 loopback was turned away")
	}
	if ok, _ := s.admitted(peerIP(&net.TCPAddr{IP: net.ParseIP("192.0.2.1"), Port: 1})); ok {
		t.Fatal("a remote address was admitted")
	}
}

func TestHTTPConnectRejectsOversizedRequestLine(t *testing.T) {
	addr, fd, cancel := startServer(t)
	defer cancel()
	c, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_, _ = c.Write([]byte("CONNECT " + strings.Repeat("a", maxHTTPRequestLine+1) + " HTTP/1.1\r\n\r\n"))
	_ = c.SetReadDeadline(time.Now().Add(time.Second))
	buf := make([]byte, 128)
	n, _ := c.Read(buf)
	if !bytes.Contains(buf[:n], []byte("431")) {
		t.Fatalf("oversized request should get 431, got %q", buf[:n])
	}
	select {
	case target := <-fd.target:
		t.Fatalf("server dialed target despite oversized request: %s", target)
	case <-time.After(100 * time.Millisecond):
	}
}

func TestCancellationClosesEstablishedTarget(t *testing.T) {
	addr, fd, cancel := startServer(t)
	c, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	_, _ = c.Write([]byte{0x05, 0x01, 0x00})
	_, _ = io.ReadFull(c, make([]byte, 2))
	_, _ = c.Write([]byte{0x05, 0x01, 0x00, 0x01, 1, 2, 3, 4, 0, 80})
	<-fd.target
	peer := <-fd.peer
	defer peer.Close()
	if _, err := io.ReadFull(c, make([]byte, 10)); err != nil {
		t.Fatal(err)
	}

	cancel()
	_ = peer.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := peer.Read(make([]byte, 1)); err == nil {
		t.Fatal("target remained open after server context cancellation")
	} else if ne, ok := err.(net.Error); ok && ne.Timeout() {
		t.Fatalf("target close timed out: %v", err)
	}
}
