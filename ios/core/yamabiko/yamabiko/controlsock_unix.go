// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//go:build unix

package yamabiko

import (
	"os"
	"strconv"
	"syscall"
)

const maxSocketPath = len(syscall.RawSockaddrUnix{}.Path) - 1

// giveSocket gives the socket to the config file's owner, and to its group
// where the group may write the config too. A service's config is its own, and
// its socket is given to the user it was installed for.
func giveSocket(path, cfgPath string) error {
	if serviceRun.user != "" {
		uid, err := strconv.Atoi(serviceRun.user)
		if err != nil {
			return err
		}
		if err := os.Chown(path, uid, -1); err != nil {
			return err
		}
		return os.Chmod(path, 0o600)
	}
	mode := os.FileMode(0o600)
	if fi, err := os.Stat(cfgPath); err == nil {
		if fi.Mode()&0o020 != 0 {
			mode = 0o660
		}
		if st, ok := fi.Sys().(*syscall.Stat_t); ok && (int(st.Uid) != os.Geteuid() || int(st.Gid) != os.Getegid()) {
			if err := os.Chown(path, int(st.Uid), int(st.Gid)); err != nil {
				return err
			}
		}
	}
	return os.Chmod(path, mode)
}
