// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//go:build unix

package yamabiko

import (
	"os"
	"syscall"
)

const maxSocketPath = len(syscall.RawSockaddrUnix{}.Path) - 1

// giveSocket gives the socket to the config file's owner, and to its group
// where the group may write the config too.
func giveSocket(path, cfgPath string) error {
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
