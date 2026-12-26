// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"context"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// controlListen opens what `control` names: a loopback address and port, or
// unix:PATH, a socket file, PATH taken from the directory of the config file
// where it is relative. The socket is given to the config file's owner: who
// may change the config may drive yamabiko, and nobody else.
func controlListen(addr, cfgPath string) (ln net.Listener, where string, err error) {
	path, ok := strings.CutPrefix(addr, "unix:")
	if !ok {
		ln, err = net.Listen("tcp", addr)
		return ln, "http://" + addr + "/", err
	}
	if !filepath.IsAbs(path) && cfgPath != "" {
		path = filepath.Join(filepath.Dir(cfgPath), path)
	}
	if len(path) > maxSocketPath {
		return nil, "", fmt.Errorf("the socket %s is a path of %d bytes, and this system takes %d at most: name a shorter one", path, len(path), maxSocketPath)
	}
	if fi, err := os.Lstat(path); err == nil {
		if fi.Mode()&os.ModeSocket == 0 {
			return nil, "", fmt.Errorf("%s is there and is not a socket; yamabiko leaves it as it is", path)
		}
		if c, err := net.DialTimeout("unix", path, time.Second); err == nil {
			c.Close()
			return nil, "", fmt.Errorf("another yamabiko answers at %s", path)
		}
		_ = os.Remove(path) // left by a run that did not get to remove it
	}
	if ln, err = net.Listen("unix", path); err != nil {
		return nil, "", err
	}
	if err := giveSocket(path, cfgPath); err != nil {
		ln.Close()
		return nil, "", fmt.Errorf("the socket %s: %w", path, err)
	}
	return ln, "unix:" + path, nil
}

// viaSocket marks a request that came through the socket: the file's
// permissions have said who may make it.
type viaSocket struct{}

func markSocket(ctx context.Context, c net.Conn) context.Context {
	if _, ok := c.(*net.UnixConn); ok {
		return context.WithValue(ctx, viaSocket{}, true)
	}
	return ctx
}
