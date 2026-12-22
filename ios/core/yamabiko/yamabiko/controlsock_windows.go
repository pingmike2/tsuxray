// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import "golang.org/x/sys/windows"

const maxSocketPath = len(windows.RawSockaddrUnix{}.Path) - 1

// giveSocket leaves the socket as the system made it: with the permissions
// of the directory it is in, the config file's, so that who may write the
// config may connect (a connection needs write access to the file).
func giveSocket(path, cfgPath string) error { return nil }
