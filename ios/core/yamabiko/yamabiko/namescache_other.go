// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//go:build !windows

package yamabiko

import (
	"os"
	"path/filepath"
)

// cacheDir is a directory only root reads: yamabiko runs as root here.
func cacheDir() string {
	if os.Geteuid() == 0 {
		return "/var/lib/tsubasa"
	}
	if dir, err := os.UserCacheDir(); err == nil {
		return filepath.Join(dir, "tsubasa")
	}
	return filepath.Join(os.TempDir(), "tsubasa")
}

// The key is kept as it is, in a file of mode 0600 in a directory of mode
// 0700: the system's permissions are what guard it.
func protectKey(key []byte) ([]byte, error)      { return append([]byte(nil), key...), nil }
func unprotectKey(sealed []byte) ([]byte, error) { return append([]byte(nil), sealed...), nil }
