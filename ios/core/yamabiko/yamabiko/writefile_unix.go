// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//go:build !windows

package yamabiko

import (
	"os"
	"path/filepath"
	"syscall"
)

// keepOwner gives the file that is to replace path to path's owner, or to
// the folder's where there is none yet. yamabiko has an administrator's
// rights where it makes an adapter, and the configuration it writes back is
// the user's: the panel reads it, and the control socket goes to its owner
// (giveSocket). Written as root's, the panel could do neither again.
func keepOwner(f *os.File, path string) {
	fi, err := os.Stat(path)
	if err != nil {
		if fi, err = os.Stat(filepath.Dir(path)); err != nil {
			return
		}
	}
	if st, ok := fi.Sys().(*syscall.Stat_t); ok && (int(st.Uid) != os.Geteuid() || int(st.Gid) != os.Getegid()) {
		_ = f.Chown(int(st.Uid), int(st.Gid)) // refused to any but root, who is the one that needs it
	}
}

// syncDir makes the rename itself durable across a sudden power loss.
func syncDir(path string) error {
	dir, err := os.Open(path)
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}
