// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import "golang.org/x/sys/windows"

const maxSocketPath = len(windows.RawSockaddrUnix{}.Path) - 1

// giveSocket leaves the socket as the system made it: with the permissions
// of the directory it is in, the config file's, so that who may write the
// config may connect (a connection needs write access to the file). A
// service's config is written by the service alone, and its socket is given to
// the user it was installed for.
func giveSocket(path, cfgPath string) error {
	if serviceRun.user == "" {
		return nil
	}
	return secure(path, windows.SE_FILE_OBJECT, socketRights(serviceRun.user))
}
