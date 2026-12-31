// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

//go:build windows

package yamabiko

import (
	"os"
	"path/filepath"
	"unsafe"

	"golang.org/x/sys/windows"

	"github.com/AFK-in-RL/tsubasa/local"
)

// cacheDir is a directory only administrators read where yamabiko runs as one, as it does with its adapter, and else the
// user's own.
func cacheDir() string {
	if windows.GetCurrentProcessToken().IsElevated() {
		if dir := local.StateDir(); dir != "" {
			return dir
		}
	} else if dir, err := os.UserCacheDir(); err == nil {
		return filepath.Join(dir, "tsubasa")
	}
	return filepath.Join(os.TempDir(), "tsubasa")
}

var keyEntropy = []byte("yamabiko names cache key")

func blob(b []byte) *windows.DataBlob {
	if len(b) == 0 {
		return &windows.DataBlob{}
	}
	return &windows.DataBlob{Size: uint32(len(b)), Data: &b[0]}
}

// protectKey seals key with DPAPI for the user yamabiko runs as: no other
// account on the machine can unseal it.
func protectKey(key []byte) ([]byte, error) {
	var out windows.DataBlob
	if err := windows.CryptProtectData(blob(key), nil, blob(keyEntropy), 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &out); err != nil {
		return nil, err
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(out.Data)))
	return append([]byte(nil), unsafe.Slice(out.Data, out.Size)...), nil
}

func unprotectKey(sealed []byte) ([]byte, error) {
	var out windows.DataBlob
	if err := windows.CryptUnprotectData(blob(sealed), nil, blob(keyEntropy), 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &out); err != nil {
		return nil, err
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(out.Data)))
	return append([]byte(nil), unsafe.Slice(out.Data, out.Size)...), nil
}
