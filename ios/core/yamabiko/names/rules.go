// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package names

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"errors"
	"fmt"
	"hash"
	"io/fs"
	"net/netip"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"strings"
)

// Verdict is what a rule says of a name.
type Verdict uint8

const (
	None   Verdict = iota // no rule names it
	Direct                // resolved outside the tunnel, and reached outside it
	Proxy                 // resolved and reached through the tunnel
	Block                 // does not exist
)

func (v Verdict) String() string {
	switch v {
	case Direct:
		return "direct"
	case Proxy:
		return "proxy"
	case Block:
		return "block"
	}
	return ""
}

// ParseVerdict reads a rule's last field.
func ParseVerdict(s string) (Verdict, bool) {
	switch strings.ToLower(strings.TrimSpace(s)) {
	case "direct":
		return Direct, true
	case "proxy":
		return Proxy, true
	case "block", "reject":
		return Block, true
	}
	return None, false
}

// Rule is one line that decided a name, kept to say so afterwards.
type Rule struct {
	Verdict Verdict
	Text    string // the rule as written, or the list and the entry in it
	// Lane is the lane a name ruled into the tunnel goes by, when the rule
	// names one ("suffix,example.com,work"): the exit that lane is set to
	// carries it. Empty, the name goes by the exit in use.
	Lane string
}

// Rules decides names. The most specific rule wins, whatever order they were
// written in: a rule for the name itself, then the rule for the longest suffix
// of it, then the first keyword it contains. Between a rule written out and an
// entry of a list for the same name, the rule written out wins.
type Rules struct {
	lanes    map[string]bool // the lanes a rule may name
	exact    map[string]*Rule
	suffix   map[string]*Rule
	keywords []keywordRule
	explicit map[string]bool // exact and suffix keys set by a rule written out
	count    int
	direct   int       // how many of them say direct
	sum      hash.Hash // of every rule added and every list entry read, in order
	lists    []ListUse
	// The lists' IPv4 networks, each with its list's rule, by how many bits
	// long they are and by their address: the narrowest that holds an address
	// is found by asking for each length in turn.
	nets [33]map[uint32]*Rule
}

// ListUse is one list a rule named, and what was read of it.
type ListUse struct {
	Value   string // as the rule writes it: a file, or an https address
	Path    string // the file read: for an address, the copy kept of it
	Remote  bool
	Missing bool    // an address with no copy yet: the rule has no names until it is fetched
	Verdict Verdict // what the rule says of the list, for its networks as for its names
	Lane    string
	List
}

// Lists are the lists the rules named, in the order of their rules.
func (r *Rules) Lists() []ListUse { return r.lists }

type keywordRule struct {
	word string
	rule *Rule
}

// NewRules returns an empty set: no name has a verdict. lanes are the lanes
// its rules may name in place of a verdict.
func NewRules(lanes ...string) *Rules {
	r := &Rules{lanes: map[string]bool{}, exact: map[string]*Rule{}, suffix: map[string]*Rule{}, explicit: map[string]bool{}, sum: sha256.New()}
	for _, l := range lanes {
		r.lanes[strings.ToLower(strings.TrimSpace(l))] = true
	}
	return r
}

// LaneName reads the name of a lane as a config writes it: lower-cased, made
// of letters, digits, '-' and '_', and none of the words a rule's last field
// already means.
func LaneName(s string) (string, error) {
	name := strings.ToLower(strings.TrimSpace(s))
	if name == "" || len(name) > 32 {
		return "", fmt.Errorf("a lane's name is 1 to 32 characters, got %q", s)
	}
	for _, c := range []byte(name) {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return "", fmt.Errorf("a lane's name is made of letters, digits, '-' and '_', got %q", s)
		}
	}
	switch name {
	case "direct", "proxy", "block", "reject", "smart":
		return "", fmt.Errorf("%q is what a rule already says, and cannot name a lane", name)
	}
	return name, nil
}

// way reads a rule's last field: a verdict, or one of the lanes, which is the
// tunnel by that lane's exit.
func (r *Rules) way(s string) (Verdict, string, error) {
	if v, ok := ParseVerdict(s); ok {
		return v, "", nil
	}
	lane := strings.ToLower(strings.TrimSpace(s))
	if r.lanes[lane] {
		return Proxy, lane, nil
	}
	if len(r.lanes) == 0 {
		return None, "", fmt.Errorf("a name is direct, proxy or block, not %q", strings.TrimSpace(s))
	}
	return None, "", fmt.Errorf("a name is direct, proxy, block or a lane of [lanes], not %q", strings.TrimSpace(s))
}

// Len is how many names, suffixes and keywords have a rule.
func (r *Rules) Len() int {
	if r == nil {
		return 0
	}
	return r.count
}

// cleanName lower-cases a name and strips the dots and wildcard marks lists
// write around one ("*.example.com", "+.example.com", ".example.com").
func cleanName(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	s = strings.TrimPrefix(s, "*")
	s = strings.TrimPrefix(s, "+")
	return strings.Trim(s, ".")
}

func validName(s string) bool {
	if s == "" || len(s) > maxNameLen {
		return false
	}
	for _, label := range strings.Split(s, ".") {
		if label == "" || len(label) > 63 {
			return false
		}
		for _, c := range []byte(label) {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
				return false
			}
		}
	}
	return true
}

// IsNameRule reports whether a line of route.rules, given its type field, is a
// rule about names (as against one about addresses).
func IsNameRule(kind string) bool {
	switch strings.ToLower(strings.TrimSpace(kind)) {
	case "domain", "full", "suffix", "domain-suffix", "keyword", "domain-keyword", "list":
		return true
	}
	return false
}

// Add reads one rule, "kind,value,verdict":
//
//	domain,www.example.com,direct    the name itself
//	suffix,example.com,proxy         the name and everything under it
//	keyword,tracker,block            any name with the word in it
//	list,names.txt,direct            every name in a file, each as a suffix
//	list,https://example.org/a.txt,block    the same, of the copy kept of an address
//	suffix,example.org,work          through the tunnel, by the lane "work"
//
// A list's path is taken from dir when it is not absolute; the copy of an
// address is under dir/fetched, and who keeps it fresh is the caller's affair.
func (r *Rules) Add(line, dir string) error {
	parts := strings.SplitN(line, ",", 3)
	if len(parts) != 3 {
		return fmt.Errorf("rule %q must be kind,value,verdict", line)
	}
	kind := strings.ToLower(strings.TrimSpace(parts[0]))
	value := strings.TrimSpace(parts[1])
	verdict, lane, err := r.way(parts[2])
	if err != nil {
		return fmt.Errorf("rule %q: %v", line, err)
	}
	says := verdict.String()
	if lane != "" {
		says = lane
	}
	text := kind + "," + value + "," + says
	fmt.Fprintf(r.sum, "%s\n", text)
	switch kind {
	case "domain", "full":
		name := cleanName(value)
		if !validName(name) {
			return fmt.Errorf("rule %q: %q is not a domain name", line, value)
		}
		r.set(r.exact, "="+name, name, &Rule{verdict, text, lane}, true)
	case "suffix", "domain-suffix":
		name := cleanName(value)
		if !validName(name) {
			return fmt.Errorf("rule %q: %q is not a domain name", line, value)
		}
		r.set(r.suffix, "."+name, name, &Rule{verdict, text, lane}, true)
	case "keyword", "domain-keyword":
		word := strings.ToLower(value)
		if word == "" || strings.ContainsAny(word, " \t") {
			return fmt.Errorf("rule %q: a keyword is a run of characters without spaces", line)
		}
		r.keyword(word, &Rule{verdict, text, lane})
	case "list":
		use, err := listUse(value, dir)
		if err != nil {
			return fmt.Errorf("rule %q: %w", line, err)
		}
		use.List, err = ReadList(use.Path)
		if use.Remote && errors.Is(err, fs.ErrNotExist) {
			use.Missing, err = true, nil
		}
		if err != nil {
			return fmt.Errorf("rule %q: %w", line, err)
		}
		use.Verdict, use.Lane = verdict, lane
		r.lists = append(r.lists, use)
		in := func(entry string) *Rule {
			return &Rule{verdict, "list," + value + "," + says + " (" + entry + ")", lane}
		}
		for _, n := range use.Nets { // of two lists with a network, the later has it
			fmt.Fprintf(r.sum, "\t%s\n", n)
			if r.nets[n.Bits()] == nil {
				r.nets[n.Bits()] = map[uint32]*Rule{}
			}
			if _, there := r.nets[n.Bits()][netKey(n.Addr())]; !there {
				r.count++
			}
			r.nets[n.Bits()][netKey(n.Addr())] = in(n.String())
		}
		for _, name := range use.Names {
			fmt.Fprintf(r.sum, "\t%s\n", name)
			r.set(r.suffix, "."+name, name, in(name), false)
		}
		for _, word := range use.Keywords {
			fmt.Fprintf(r.sum, "\t~%s\n", word)
			r.keyword(word, in(word))
		}
	default:
		return fmt.Errorf("rule %q has no such kind %q", line, parts[0])
	}
	return nil
}

func netKey(a netip.Addr) uint32 {
	b := a.As4()
	return uint32(b[0])<<24 | uint32(b[1])<<16 | uint32(b[2])<<8 | uint32(b[3])
}

// Net is the rule of the narrowest network a list holds for addr and how
// many bits long that network is; nil for none.
func (r *Rules) Net(addr netip.Addr) (*Rule, int) {
	if r == nil || !addr.Is4() {
		return nil, 0
	}
	key := netKey(addr)
	for bits := 32; bits >= 0; bits-- {
		if m := r.nets[bits]; m != nil {
			if rule := m[key&^(1<<(32-bits)-1)]; rule != nil {
				return rule, bits
			}
		}
	}
	return nil, 0
}

// Networks are the lists' networks by where a route has to send them for
// their rule to see them: outside the tunnel those that go direct, into it
// the rest -- by a lane, by the exit in use, or to be refused there.
func (r *Rules) Networks() (outside, inside []netip.Prefix) {
	if r == nil {
		return nil, nil
	}
	for bits, m := range r.nets {
		for key, rule := range m {
			p := netip.PrefixFrom(netip.AddrFrom4([4]byte{byte(key >> 24), byte(key >> 16), byte(key >> 8), byte(key)}), bits)
			if rule.Verdict == Direct {
				outside = append(outside, p)
			} else {
				inside = append(inside, p)
			}
		}
	}
	return outside, inside
}

func (r *Rules) keyword(word string, rule *Rule) {
	r.keywords = append(r.keywords, keywordRule{word, rule})
	r.count++
	if rule.Verdict == Direct {
		r.direct++
	}
}

// listUse is where the list a rule names is read from. An address is https:
// a list fetched in the clear is one anybody on the way can rewrite.
func listUse(value, dir string) (ListUse, error) {
	u, err := url.Parse(value)
	switch {
	case err == nil && u.Scheme == "https" && u.Host != "":
		sum := sha256.Sum256([]byte(value))
		base := strings.Map(func(c rune) rune {
			if c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '.' || c == '-' || c == '_' {
				return c
			}
			return -1
		}, path.Base(u.Path))
		return ListUse{Value: value, Path: filepath.Join(dir, "fetched", fmt.Sprintf("%.40s-%x", base, sum[:4])), Remote: true}, nil
	case strings.Contains(value, "://"):
		return ListUse{}, fmt.Errorf("a list at an address is fetched over https, not as %q", value)
	case filepath.IsAbs(value):
		return ListUse{Value: value, Path: value}, nil
	}
	return ListUse{Value: value, Path: filepath.Join(dir, value)}, nil
}

// Same reports whether r and o are the same rules, read the same way: the
// same lines in the same order, and lists of the same names.
func (r *Rules) Same(o *Rules) bool {
	if r == nil || o == nil {
		return r == o
	}
	return string(r.sum.Sum(nil)) == string(o.sum.Sum(nil))
}

// CheckRule says whether a rule can be read, without reading any list it
// names. lanes are the lanes it may name.
func CheckRule(line string, lanes ...string) error {
	r := NewRules(lanes...)
	parts := strings.SplitN(line, ",", 3)
	if len(parts) == 3 && strings.EqualFold(strings.TrimSpace(parts[0]), "list") {
		if _, _, err := r.way(parts[2]); err != nil {
			return fmt.Errorf("rule %q: %v", line, err)
		}
		if strings.TrimSpace(parts[1]) == "" {
			return fmt.Errorf("rule %q names no list", line)
		}
		if _, err := listUse(strings.TrimSpace(parts[1]), ""); err != nil {
			return fmt.Errorf("rule %q: %w", line, err)
		}
		return nil
	}
	return r.Add(line, "")
}

func (r *Rules) set(m map[string]*Rule, key, name string, rule *Rule, explicit bool) {
	old, there := m[name]
	if !there {
		r.count++
	} else if !explicit && r.explicit[key] {
		return // a list does not overrule a rule written out
	}
	if there && old.Verdict == Direct {
		r.direct--
	}
	if rule.Verdict == Direct {
		r.direct++
	}
	m[name] = rule
	if explicit {
		r.explicit[key] = true
	}
}

// Match returns the verdict on name and the rule that gave it, or None.
func (r *Rules) Match(name string) (Verdict, *Rule) {
	if r == nil || r.count == 0 {
		return None, nil
	}
	name = strings.Trim(strings.ToLower(name), ".")
	if rule := r.exact[name]; rule != nil {
		return rule.Verdict, rule
	}
	for rest := name; rest != ""; {
		if rule := r.suffix[rest]; rule != nil {
			return rule.Verdict, rule
		}
		i := strings.IndexByte(rest, '.')
		if i < 0 {
			break
		}
		rest = rest[i+1:]
	}
	for _, k := range r.keywords {
		if strings.Contains(name, k.word) {
			return k.rule.Verdict, k.rule
		}
	}
	return None, nil
}

// listNet reads an IPv4 network or address ('a'), or one of IPv6 ('s'): the
// tunnel's routes are IPv4.
func listNet(s string) (string, byte) {
	p, err := netip.ParsePrefix(s)
	if err != nil {
		a, err := netip.ParseAddr(s)
		if err != nil {
			return "", 0
		}
		p = netip.PrefixFrom(a, a.BitLen())
	}
	if !p.Addr().Is4() {
		return "", 's'
	}
	return p.Masked().String(), 'a'
}

// maxListEntries bounds one list file.
const maxListEntries = 1 << 20

// List is what a list file holds for the rules.
type List struct {
	Names    []string // each a suffix
	Keywords []string
	Nets     []netip.Prefix // IPv4 networks and addresses: not names, and the caller's to route
	Skipped  int            // lines that are rules of another kind: about programs, IPv6, network numbers
}

// ReadList reads a file of domain names; see ParseList.
func ReadList(path string) (List, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return List{}, err
	}
	return ParseList(path, data)
}

// ParseList reads domain names, one to a line, in any of the forms such lists
// are published in:
//
//	example.com          .example.com        *.example.com      +.example.com
//	DOMAIN-SUFFIX,example.com               DOMAIN,example.com
//	DOMAIN-KEYWORD,tracker                  (a keyword, not a name)
//	server=/example.com/114.114.114.114     (a dnsmasq configuration)
//	  - '+.example.com'                     (a YAML list)
//
// Blank lines, comments (#, //, ;) and a "payload:" heading are skipped. An
// IPv4 network or address (IP-CIDR, or bare) is kept apart in Nets. A line
// that is a rule of another kind (IP-CIDR6, PROCESS-NAME, IP-ASN) is passed
// over and counted. A line that is none of these fails the whole list: one
// half read would send the names it lost the wrong way without a word. from
// is said in the errors.
func ParseList(from string, data []byte) (List, error) {
	var out List
	sc := bufio.NewScanner(bytes.NewReader(data))
	sc.Buffer(make([]byte, 64<<10), 1<<20)
	for n := 1; sc.Scan(); n++ {
		line := strings.TrimSpace(strings.TrimPrefix(sc.Text(), "\xef\xbb\xbf"))
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, "//") || strings.HasPrefix(line, ";") || line == "payload:" {
			continue
		}
		entry, kind := listEntry(line)
		switch kind {
		case 'n':
			out.Names = append(out.Names, entry)
		case 'k':
			out.Keywords = append(out.Keywords, entry)
		case 'a':
			out.Nets = append(out.Nets, netip.MustParsePrefix(entry))
		case 's':
			out.Skipped++
		default:
			return List{}, fmt.Errorf("%s line %d: %q is not a domain name or a network in any form a list is written in", from, n, line)
		}
		if len(out.Names)+len(out.Keywords)+len(out.Nets) > maxListEntries {
			return List{}, fmt.Errorf("%s holds more than %d entries", from, maxListEntries)
		}
	}
	if err := sc.Err(); err != nil {
		return List{}, fmt.Errorf("%s: %w", from, err)
	}
	if len(out.Names)+len(out.Keywords)+len(out.Nets) == 0 {
		return List{}, fmt.Errorf("%s names no domain and no network", from)
	}
	return out, nil
}

// listEntry reads one line of a list: a name ('n'), a keyword ('k'), an IPv4
// network ('a', as a prefix), a rule of another kind to pass over ('s'), or
// nothing a list holds (0).
func listEntry(line string) (string, byte) {
	if i := strings.Index(line, " #"); i >= 0 { // a comment after the entry
		line = strings.TrimSpace(line[:i])
	}
	line = strings.TrimSpace(strings.TrimPrefix(line, "- ")) // a YAML list item
	line = strings.Trim(line, `'"`)
	if rest, ok := strings.CutPrefix(line, "server=/"); ok { // dnsmasq
		name, _, found := strings.Cut(rest, "/")
		if !found {
			return "", 0
		}
		line = name
	} else if kind, rest, found := strings.Cut(line, ","); found {
		value, _, _ := strings.Cut(rest, ",") // a policy may follow
		value = strings.TrimSpace(value)
		switch kind = strings.ToUpper(strings.TrimSpace(kind)); {
		case kind == "DOMAIN-SUFFIX" || kind == "DOMAIN":
			line = value
		case kind == "DOMAIN-KEYWORD":
			word := strings.ToLower(value)
			if word == "" || strings.ContainsAny(word, " \t") {
				return "", 0
			}
			return word, 'k'
		case kind == "IP-CIDR":
			return listNet(value)
		case kind != "" && strings.Trim(kind, "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-") == "":
			return "", 's'
		default:
			return "", 0
		}
	} else if net, kind := listNet(line); kind != 0 {
		return net, kind
	}
	if name := cleanName(line); validName(name) {
		return name, 'n'
	}
	return "", 0
}
