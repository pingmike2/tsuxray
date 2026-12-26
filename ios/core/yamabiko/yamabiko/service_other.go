// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import "errors"

func serviceFlags() func() bool { return func() bool { return false } }

func startWithSystem(bool) error { return errors.New("no system has yamabiko as a service yet") }
