// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package names

import (
	"encoding/binary"
	"fmt"
	"net/netip"
	"sort"
)

// Set is a set of IPv4 addresses given as prefixes: the addresses the system
// routes outside the tunnel.
type Set struct {
	lo, hi []uint32 // sorted ranges that do not touch
}

// NewSet builds the set of every address in cidrs.
func NewSet(cidrs []string) (*Set, error) {
	type span struct{ lo, hi uint32 }
	spans := make([]span, 0, len(cidrs))
	for _, c := range cidrs {
		p, err := netip.ParsePrefix(c)
		if err != nil || !p.Addr().Is4() {
			return nil, fmt.Errorf("names: %q is not an IPv4 prefix", c)
		}
		a := p.Masked().Addr().As4()
		lo := binary.BigEndian.Uint32(a[:])
		spans = append(spans, span{lo, lo | (uint32(1)<<(32-p.Bits()) - 1)})
	}
	sort.Slice(spans, func(i, j int) bool { return spans[i].lo < spans[j].lo })
	s := &Set{}
	for _, sp := range spans {
		if n := len(s.hi); n > 0 && (sp.lo <= s.hi[n-1] || sp.lo == s.hi[n-1]+1) {
			if sp.hi > s.hi[n-1] {
				s.hi[n-1] = sp.hi
			}
			continue
		}
		s.lo, s.hi = append(s.lo, sp.lo), append(s.hi, sp.hi)
	}
	return s, nil
}

// Contains reports whether a is in the set. A nil set holds nothing.
func (s *Set) Contains(a netip.Addr) bool {
	if s == nil || !a.Is4() {
		return false
	}
	b := a.As4()
	v := binary.BigEndian.Uint32(b[:])
	i := sort.Search(len(s.lo), func(i int) bool { return s.lo[i] > v })
	return i > 0 && v <= s.hi[i-1]
}
