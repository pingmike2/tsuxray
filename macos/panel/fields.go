package main

import (
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"

	toml "github.com/pelletier/go-toml"
)

// nodeSpec is the part of a subscribe.Node the dashboard needs. Passwords are
// never sent to the browser.
type nodeSpec struct {
	Name      string `json:"name"`
	Server    string `json:"server"`
	Transport string `json:"transport"`
	SNI       string `json:"sni"`
	Look      string `json:"look"`
	Hello     string `json:"hello,omitempty"`
	Also      string `json:"also,omitempty"`
	Via       string `json:"via,omitempty"`
	IP        string `json:"ip,omitempty"`
}

// rawFields mirrors yamabiko 313.71's cfgFields JSON (GET/POST /config/fields).
// It is also what the panel writes back to the config file while the core is
// stopped. Keep the json tags in sync with internal/yamabiko/fields.go.
type rawFields struct {
	Exits            []string    `json:"exits"`
	Nodes            []string    `json:"nodes"`
	NodeSpecs        *[]nodeSpec `json:"node_specs,omitempty"`
	HasPassword      bool        `json:"has_password,omitempty"`
	Password         string      `json:"password,omitempty"`
	Active           string      `json:"active"`
	TunAddr          string      `json:"tun_addr"`
	Tun              string      `json:"tun"`
	TunMTU           int         `json:"tun_mtu"`
	LetIn            *bool       `json:"let_in,omitempty"`
	MTU              int         `json:"mtu"`
	MaxRate          string      `json:"max_rate"`
	ConnWindow       string      `json:"conn_window"`
	Transport        string      `json:"transport"`
	Mode             string      `json:"mode"`
	SocksListen      string      `json:"socks_listen"`
	Window           string      `json:"window"`
	Policy           string      `json:"policy"`
	Calibrate        bool        `json:"calibrate"`
	PMTU             bool        `json:"pmtu"`
	Keepalive        string      `json:"keepalive"`
	Hop              string      `json:"hop"`
	Report           string      `json:"report"`
	Autotune         string      `json:"autotune"`
	Verbose          bool        `json:"verbose"`
	FECEnabled       bool        `json:"fec_enabled"`
	FECGen           int         `json:"fec_gen"`
	FECMin           int         `json:"fec_min"`
	FECTarget        float64     `json:"fec_target"`
	FECHARQ          bool        `json:"fec_harq"`
	Look             string      `json:"look"`
	LookName         string      `json:"look_name"`
	ServerPorts      []uint16    `json:"server_ports,omitempty"`
	LookCut          []string    `json:"look_cut,omitempty"`
	Domestic         string      `json:"domestic"`
	Direct           []string    `json:"direct"`
	RouteRules       []string    `json:"route_rules"`
	RouteIPv6        string      `json:"route_ipv6"`
	DNS              []string    `json:"dns"`
	RouteSplit       string      `json:"route_split,omitempty"`
	RouteRefresh     string      `json:"route_refresh,omitempty"`
	RouteDefaultLane string      `json:"route_default_lane,omitempty"`
	Control          string      `json:"control"`
	Metrics          string      `json:"metrics"`
	Reorder          bool        `json:"reorder"`
	ReorderHold      string      `json:"reorder_hold"`
	ReorderDepth     int         `json:"reorder_depth"`
	Paths            int         `json:"paths"`
	AppsSmartDNS     string      `json:"apps_smart_dns"`

	NamesEnabled  *bool    `json:"names_enabled,omitempty"`
	NamesAuto     *bool    `json:"names_auto,omitempty"`
	NamesRemember *bool    `json:"names_remember,omitempty"`
	NamesAtOnce   *bool    `json:"names_at_once,omitempty"`
	NamesDomestic []string `json:"names_domestic,omitempty"`
	NamesProbe    []string `json:"names_probe,omitempty"`
	NamesSubnet   string   `json:"names_subnet,omitempty"`
	NamesStale    string   `json:"names_serve_stale,omitempty"`

	RenewFlows *bool `json:"renew_flows,omitempty"`
	StreamsTCP *bool `json:"streams_tcp,omitempty"`
	StreamsUDP *bool `json:"streams_udp,omitempty"`
	StreamsH3  *bool `json:"streams_http3,omitempty"`

	SocksAllow []string          `json:"socks_allow,omitempty"`
	SocksNoKey []string          `json:"socks_no_key,omitempty"`
	SocksKeys  map[string]string `json:"socks_keys,omitempty"`

	Lanes map[string]string `json:"lanes,omitempty"`

	GatewayEnabled *bool    `json:"gateway_enabled,omitempty"`
	GatewayLAN     []string `json:"gateway_lan,omitempty"`
	MeshDir        string   `json:"mesh_dir,omitempty"`
	MeshFind       *bool    `json:"mesh_find,omitempty"`

	SubURL     string   `json:"sub_url"`
	SubUpdated string   `json:"sub_updated"`
	SubNodes   []string `json:"sub_nodes"`
}

// uiIncoming is the fields JSON the browser posts back. It has the raw fields
// plus the dashboard-only keys.
type uiIncoming struct {
	rawFields
	RouteMode string `json:"route_mode"`
}

func defaultTunIP(ip string) string {
	ip = strings.TrimSpace(ip)
	if ip == "" || ip == "10.9.0.2/24" {
		return "10.9.0.0/24"
	}
	return ip
}

func parseTsubasaLink(raw string) (nodeSpec, bool) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.Scheme != "tsubasa" || u.Host == "" {
		return nodeSpec{}, false
	}
	q := u.Query()
	// 严格只接受 313.71 链接字段；旧 x-transport/fec/cc/streams/hop/max-rate/obfs 等直接拒绝。
	allowedKeys := map[string]bool{"password": true, "transport": true, "look": true, "sni": true, "hello": true, "via": true, "ip": true, "also": true}
	for k := range q {
		if !allowedKeys[strings.ToLower(k)] {
			return nodeSpec{}, false
		}
	}
	name := u.Fragment
	if name == "" {
		name = u.Host
	}
	// 313.71 链接只接受 canonical 字段；旧 x-transport/tcp/auto/obfs 别名直接拒绝。
	tr := strings.ToLower(q.Get("transport"))
	if tr == "" {
		tr = "udp"
	}
	if tr != "udp" && tr != "faketcp" && tr != "faketcp-auto" {
		return nodeSpec{}, false
	}
	look := strings.ToLower(q.Get("look"))
	if look != "" && look != "quic" && look != "tls" {
		return nodeSpec{}, false
	}
	if look == "quic" && tr != "udp" && tr != "faketcp-auto" {
		return nodeSpec{}, false
	}
	if look == "tls" && tr != "faketcp" {
		return nodeSpec{}, false
	}
	hello := strings.ToLower(q.Get("hello"))
	if hello != "" && hello != "browser" {
		return nodeSpec{}, false
	}
	return nodeSpec{
		Name:      name,
		Server:    u.Host,
		Transport: tr,
		SNI:       q.Get("sni"),
		Look:      look,
		Hello:     hello,
		Also:      q.Get("also"),
		Via:       q.Get("via"),
		// 默认隧道网段固定 10.9.0.0/24（客户端默认 tun-addr 10.9.0.2/24），
		// 链接里不再逐个节点写 ip=；自定义 ip 才覆盖。
		IP: defaultTunIP(q.Get("ip")),
	}, true
}

func specsFromNodes(nodes []string) []nodeSpec {
	out := make([]nodeSpec, 0, len(nodes))
	for _, l := range nodes {
		if strings.TrimSpace(l) == "" {
			continue
		}
		if n, ok := parseTsubasaLink(l); ok {
			out = append(out, n)
		}
	}
	return out
}

func mapOf(m map[string]interface{}, key string) map[string]interface{} {
	if v, ok := m[key].(map[string]interface{}); ok {
		return v
	}
	if v, ok := m[key].(map[interface{}]interface{}); ok {
		out := map[string]interface{}{}
		for k, val := range v {
			if s, ok := k.(string); ok {
				out[s] = val
			}
		}
		return out
	}
	return map[string]interface{}{}
}

func strAt(m map[string]interface{}, key string) string {
	if m == nil {
		return ""
	}
	if s, ok := m[key].(string); ok {
		return s
	}
	return ""
}

func boolAt(m map[string]interface{}, key string) (bool, bool) {
	if m == nil {
		return false, false
	}
	if b, ok := m[key].(bool); ok {
		return b, true
	}
	return false, false
}

func boolPtrAt(m map[string]interface{}, key string) *bool {
	if b, ok := boolAt(m, key); ok {
		return &b
	}
	return nil
}

func intAt(m map[string]interface{}, key string) (int, bool) {
	if m == nil {
		return 0, false
	}
	switch v := m[key].(type) {
	case int64:
		return int(v), true
	case int:
		return v, true
	case float64:
		return int(v), true
	}
	return 0, false
}

func floatAt(m map[string]interface{}, key string) (float64, bool) {
	if m == nil {
		return 0, false
	}
	switch v := m[key].(type) {
	case float64:
		return v, true
	case int64:
		return float64(v), true
	case int:
		return float64(v), true
	}
	return 0, false
}

func strsAt(m map[string]interface{}, key string) ([]string, bool) {
	if m == nil {
		return nil, false
	}
	v, ok := m[key]
	if !ok {
		return nil, false
	}
	arr, ok := v.([]interface{})
	if !ok {
		if ss, ok := v.([]string); ok {
			return append([]string{}, ss...), true
		}
		return nil, false
	}
	out := make([]string, 0, len(arr))
	for _, e := range arr {
		if s, ok := e.(string); ok {
			out = append(out, s)
		}
	}
	return out, true
}

func strMapAt(m map[string]interface{}, key string) map[string]string {
	out := map[string]string{}
	sub := mapOf(m, key)
	for k, v := range sub {
		if s, ok := v.(string); ok {
			out[k] = s
		}
	}
	return out
}

func fieldsFromTOML(data []byte) (rawFields, error) {
	var m map[string]interface{}
	if err := toml.Unmarshal(data, &m); err != nil {
		return rawFields{}, err
	}
	f := rawFields{}
	f.Exits, _ = strsAt(m, "exits")
	if len(f.Exits) == 0 {
		if servers, _ := strsAt(m, "server"); len(servers) > 0 {
			for _, s := range servers {
				if s = strings.TrimSpace(s); s != "" {
					f.Exits = append(f.Exits, s+"="+s)
				}
			}
		}
	}
	f.Nodes, _ = strsAt(m, "nodes")
	f.Password = strAt(m, "password")
	f.HasPassword = f.Password != ""
	f.Active = strAt(m, "active")
	f.TunAddr = strAt(m, "tun-addr")
	f.LetIn = boolPtrAt(m, "let-in")
	f.Tun = strAt(m, "tun")
	if f.Tun == "" {
		f.Tun = "yamabiko0"
	}
	if v, ok := intAt(m, "tun-mtu"); ok {
		f.TunMTU = v
	} else {
		f.TunMTU = 1380
	}
	if v, ok := intAt(m, "mtu"); ok {
		f.MTU = v
	} else {
		f.MTU = 1452
	}
	f.MaxRate = strAt(m, "max-rate")
	f.ConnWindow = strAt(m, "conn-window")
	f.Transport = strings.ToLower(strings.TrimSpace(strAt(m, "transport")))
	if f.Transport != "faketcp" && f.Transport != "faketcp-auto" {
		f.Transport = "udp"
	}
	f.Mode = strAt(m, "mode")
	f.SocksListen = strAt(m, "socks-listen")
	f.Window = strAt(m, "window")
	if f.Window == "" {
		f.Window = "auto"
	}
	f.Policy = strAt(m, "policy")
	if f.Policy == "" {
		f.Policy = "auto"
	}
	if b, ok := boolAt(m, "calibrate"); ok {
		f.Calibrate = b
	} else {
		f.Calibrate = true
	}
	if b, ok := boolAt(m, "pmtu"); ok {
		f.PMTU = b
	} else {
		f.PMTU = true
	}
	f.Keepalive = strAt(m, "keepalive")
	if f.Keepalive == "" {
		f.Keepalive = "15s"
	}
	f.Hop = strAt(m, "hop")
	f.Report = strAt(m, "report")
	f.Autotune = strAt(m, "autotune")
	if b, ok := boolAt(m, "verbose"); ok {
		f.Verbose = b
	}
	if b, ok := boolAt(m, "reorder"); ok {
		f.Reorder = b
	} else {
		f.Reorder = true
	}
	f.ReorderHold = strAt(m, "reorder-hold")
	if v, ok := intAt(m, "reorder-depth"); ok {
		f.ReorderDepth = v
	}
	if v, ok := intAt(m, "paths"); ok {
		f.Paths = v
	} else {
		f.Paths = 1
	}
	f.Control = strAt(m, "control")
	f.Metrics = strAt(m, "metrics")

	// look
	look := strings.ToLower(strings.TrimSpace(strAt(m, "look")))
	if look != "quic" && look != "tls" {
		look = ""
	}
	f.Look = look
	if look != "" {
		f.LookName = strings.TrimSpace(strAt(m, "look-name"))
		if sp := strAt(m, "server-ports"); sp != "" {
			for _, part := range strings.FieldsFunc(sp, func(r rune) bool { return r == ',' || r == ' ' }) {
				if n, err := strconv.Atoi(strings.TrimSpace(part)); err == nil && n > 0 && n < 65536 {
					f.ServerPorts = append(f.ServerPorts, uint16(n))
				}
			}
		}
	}

	fec := mapOf(m, "fec")
	f.FECEnabled, _ = boolAt(fec, "enabled")
	if v, ok := intAt(fec, "gen"); ok {
		f.FECGen = v
	} else {
		f.FECGen = 16
	}
	if v, ok := intAt(fec, "min"); ok {
		f.FECMin = v
	}
	if v, ok := floatAt(fec, "target"); ok {
		f.FECTarget = v
	}
	if b, ok := boolAt(fec, "harq"); ok {
		f.FECHARQ = b
	} else {
		f.FECHARQ = true
	}

	route := mapOf(m, "route")
	dom := strings.ToLower(strings.TrimSpace(strAt(route, "domestic")))
	if cd, ok := boolAt(route, "china-direct"); ok && dom == "" {
		if cd {
			dom = "cn"
		} else {
			dom = "none"
		}
	}
	if dom == "" {
		dom = "cn"
	}
	f.Domestic = dom
	f.Direct, _ = strsAt(route, "direct")
	f.RouteRules, _ = strsAt(route, "rules")
	f.RouteIPv6 = strAt(route, "ipv6")
	if f.RouteIPv6 == "" {
		f.RouteIPv6 = "block"
	}
	f.RouteSplit = strAt(route, "split")
	f.RouteRefresh = strAt(route, "refresh")
	f.RouteDefaultLane = strAt(route, "default-lane")
	if v, ok := strsAt(m, "dns"); ok {
		f.DNS = v
	} else {
		f.DNS = []string{"1.1.1.1", "8.8.8.8"}
	}

	// 313.71 起 [apps] 已被 route.rules 的 app 规则取代；只保留 smart-dns（新核心仍读 apps.smart-dns）。
	apps := mapOf(m, "apps")
	f.AppsSmartDNS = strAt(apps, "smart-dns")
	if f.AppsSmartDNS == "" {
		f.AppsSmartDNS = "1.1.1.1"
	}

	names := mapOf(m, "names")
	f.NamesEnabled = boolPtrAt(names, "enabled")
	f.NamesAuto = boolPtrAt(names, "auto")
	f.NamesRemember = boolPtrAt(names, "remember")
	f.NamesAtOnce = boolPtrAt(names, "at-once")
	f.NamesDomestic, _ = strsAt(names, "domestic")
	f.NamesProbe, _ = strsAt(names, "probe")
	f.NamesSubnet = strAt(names, "subnet")
	f.NamesStale = strAt(names, "serve-stale")

	f.RenewFlows = boolPtrAt(m, "renew-flows")
	streams := mapOf(m, "streams")
	f.StreamsTCP = boolPtrAt(streams, "tcp")
	f.StreamsUDP = boolPtrAt(streams, "udp")
	f.StreamsH3 = boolPtrAt(streams, "http3")

	socks := mapOf(m, "socks")
	f.SocksAllow, _ = strsAt(socks, "allow")
	f.SocksNoKey, _ = strsAt(socks, "no-key")
	f.SocksKeys = strMapAt(m, "socks-keys")

	f.Lanes = strMapAt(m, "lanes")

	gateway := mapOf(m, "gateway")
	f.GatewayEnabled = boolPtrAt(gateway, "enabled")
	f.GatewayLAN, _ = strsAt(gateway, "lan")
	mesh := mapOf(m, "mesh")
	f.MeshDir = strAt(mesh, "dir")
	f.MeshFind = boolPtrAt(mesh, "find")

	sub := mapOf(m, "subscription")
	f.SubURL = strAt(sub, "url")
	f.SubUpdated = strAt(sub, "updated")
	f.SubNodes, _ = strsAt(sub, "nodes")
	if f.Nodes == nil {
		f.Nodes = []string{}
	}
	if f.Lanes == nil {
		f.Lanes = map[string]string{}
	}
	return f, nil
}

// composeTOML renders the fields as a 313.71 config (same shape as
// internal/yamabiko/fields.go composeTOML).
func composeTOML(f rawFields, password string) string {
	var b strings.Builder
	q := strconv.Quote
	arr := func(items []string) string {
		parts := make([]string, 0, len(items))
		for _, s := range items {
			if s = strings.TrimSpace(s); s != "" {
				parts = append(parts, q(s))
			}
		}
		return "[" + strings.Join(parts, ", ") + "]"
	}
	b.WriteString("# yamabiko.toml — written by the yamabiko control panel\n")
	if password != "" {
		fmt.Fprintf(&b, "password = %s\n", q(password))
	}
	if len(f.Exits) > 0 {
		fmt.Fprintf(&b, "exits  = %s\n", arr(f.Exits))
	}
	if len(f.Nodes) > 0 || len(f.Exits) == 0 {
		fmt.Fprintf(&b, "nodes  = %s\n", arr(f.Nodes))
	}
	if f.Active != "" {
		fmt.Fprintf(&b, "active = %s\n", q(f.Active))
	}
	fmt.Fprintf(&b, "tun-addr = %s\n", q(f.TunAddr))
	if f.LetIn != nil {
		fmt.Fprintf(&b, "let-in = %v\n", *f.LetIn)
	}
	fmt.Fprintf(&b, "tun      = %s\n", q(f.Tun))
	fmt.Fprintf(&b, "tun-mtu  = %d\n", f.TunMTU)
	fmt.Fprintf(&b, "mtu      = %d\n", f.MTU)
	if r := strings.TrimSpace(f.MaxRate); r != "" {
		fmt.Fprintf(&b, "max-rate = %s\n", q(r))
	}
	if w := strings.TrimSpace(f.ConnWindow); w != "" {
		fmt.Fprintf(&b, "conn-window = %s\n", q(w))
	}
	tp := strings.TrimSpace(f.Transport)
	if tp != "faketcp" && tp != "faketcp-auto" {
		tp = "udp"
	}
	fmt.Fprintf(&b, "transport = %s\n", q(tp))
	if look := strings.ToLower(strings.TrimSpace(f.Look)); look != "" && look != "none" {
		fmt.Fprintf(&b, "look = %s\n", q(look))
	}
	if name := strings.TrimSpace(f.LookName); name != "" {
		fmt.Fprintf(&b, "look-name = %s\n", q(name))
	}
	if len(f.ServerPorts) > 0 {
		parts := make([]string, 0, len(f.ServerPorts))
		for _, p := range f.ServerPorts {
			parts = append(parts, strconv.Itoa(int(p)))
		}
		fmt.Fprintf(&b, "server-ports = %s\n", strings.Join(parts, ", "))
	}
	if f.Mode != "" {
		fmt.Fprintf(&b, "mode = %s\n", q(f.Mode))
	}
	if f.SocksListen != "" {
		fmt.Fprintf(&b, "socks-listen = %s\n", q(f.SocksListen))
	}
	if f.DNS != nil {
		fmt.Fprintf(&b, "dns = %s\n", arr(f.DNS))
	}
	fmt.Fprintf(&b, "window   = %s\n", q(f.Window))
	fmt.Fprintf(&b, "policy   = %s\n", q(f.Policy))
	fmt.Fprintf(&b, "calibrate = %v\n", f.Calibrate)
	fmt.Fprintf(&b, "pmtu      = %v\n", f.PMTU)
	fmt.Fprintf(&b, "reorder   = %v\n", f.Reorder)
	if h := strings.TrimSpace(f.ReorderHold); h != "" {
		fmt.Fprintf(&b, "reorder-hold = %s\n", q(h))
	}
	if f.ReorderDepth > 0 {
		fmt.Fprintf(&b, "reorder-depth = %d\n", f.ReorderDepth)
	}
	if f.Paths > 1 {
		fmt.Fprintf(&b, "paths     = %d\n", f.Paths)
	}
	if f.Keepalive != "" {
		fmt.Fprintf(&b, "keepalive = %s\n", q(f.Keepalive))
	}
	if f.RenewFlows != nil {
		fmt.Fprintf(&b, "renew-flows = %v\n", *f.RenewFlows)
	}
	if f.Hop != "" {
		fmt.Fprintf(&b, "hop       = %s\n", q(f.Hop))
	}
	if f.Report != "" {
		fmt.Fprintf(&b, "report   = %s\n", q(f.Report))
	}
	if f.Autotune != "" {
		fmt.Fprintf(&b, "autotune = %s\n", q(f.Autotune))
	}
	if f.Verbose {
		fmt.Fprintf(&b, "verbose  = true\n")
	}
	if f.Control != "" {
		fmt.Fprintf(&b, "control  = %s\n", q(f.Control))
	}
	if f.Metrics != "" {
		fmt.Fprintf(&b, "metrics  = %s\n", q(f.Metrics))
	}
	fmt.Fprintf(&b, "\n[fec]\nenabled = %v\ngen = %d\nmin = %d\n", f.FECEnabled, f.FECGen, f.FECMin)
	if f.FECTarget != 0 {
		fmt.Fprintf(&b, "target = %v\n", f.FECTarget)
	}
	fmt.Fprintf(&b, "harq = %v\n", f.FECHARQ)
	fmt.Fprintf(&b, "\n[route]\n")
	if home := strings.ToLower(strings.TrimSpace(f.Domestic)); home != "" {
		fmt.Fprintf(&b, "domestic = %s\n", q(home))
	}
	if len(f.Direct) > 0 {
		fmt.Fprintf(&b, "direct = %s\n", arr(f.Direct))
	}
	if len(f.RouteRules) > 0 {
		fmt.Fprintf(&b, "rules = %s\n", arr(f.RouteRules))
	}
	if v := strings.TrimSpace(f.RouteIPv6); v != "" {
		fmt.Fprintf(&b, "ipv6 = %s\n", q(v))
	}
	if v := strings.TrimSpace(f.RouteRefresh); v != "" {
		fmt.Fprintf(&b, "refresh = %s\n", q(v))
	}
	if v := strings.TrimSpace(f.RouteSplit); v != "" {
		fmt.Fprintf(&b, "split = %s\n", q(v))
	}
	if v := strings.TrimSpace(f.RouteDefaultLane); v != "" {
		fmt.Fprintf(&b, "default-lane = %s\n", q(v))
	}
	if smartDNS := strings.TrimSpace(f.AppsSmartDNS); smartDNS != "" {
		fmt.Fprintf(&b, "\n[apps]\nsmart-dns = %s\n", q(smartDNS))
	}
	if f.NamesEnabled != nil || f.NamesAuto != nil || f.NamesRemember != nil || f.NamesAtOnce != nil || f.NamesDomestic != nil || f.NamesProbe != nil || strings.TrimSpace(f.NamesSubnet) != "" || strings.TrimSpace(f.NamesStale) != "" {
		b.WriteString("\n[names]\n")
		if f.NamesEnabled != nil {
			fmt.Fprintf(&b, "enabled = %v\n", *f.NamesEnabled)
		}
		if f.NamesAuto != nil {
			fmt.Fprintf(&b, "auto = %v\n", *f.NamesAuto)
		}
		if f.NamesRemember != nil {
			fmt.Fprintf(&b, "remember = %v\n", *f.NamesRemember)
		}
		if f.NamesAtOnce != nil {
			fmt.Fprintf(&b, "at-once = %v\n", *f.NamesAtOnce)
		}
		if f.NamesDomestic != nil {
			fmt.Fprintf(&b, "domestic = %s\n", arr(f.NamesDomestic))
		}
		if f.NamesProbe != nil {
			fmt.Fprintf(&b, "probe = %s\n", arr(f.NamesProbe))
		}
		if v := strings.TrimSpace(f.NamesSubnet); v != "" {
			fmt.Fprintf(&b, "subnet = %s\n", q(v))
		}
		if v := strings.TrimSpace(f.NamesStale); v != "" {
			fmt.Fprintf(&b, "serve-stale = %s\n", q(v))
		}
	}
	if f.StreamsTCP != nil || f.StreamsUDP != nil || f.StreamsH3 != nil {
		b.WriteString("\n[streams]\n")
		if f.StreamsTCP != nil {
			fmt.Fprintf(&b, "tcp = %v\n", *f.StreamsTCP)
		}
		if f.StreamsUDP != nil {
			fmt.Fprintf(&b, "udp = %v\n", *f.StreamsUDP)
		}
		if f.StreamsH3 != nil {
			fmt.Fprintf(&b, "http3 = %v\n", *f.StreamsH3)
		}
	}
	if f.SocksAllow != nil || f.SocksNoKey != nil {
		b.WriteString("\n[socks]\n")
		if f.SocksAllow != nil {
			fmt.Fprintf(&b, "allow = %s\n", arr(f.SocksAllow))
		}
		if f.SocksNoKey != nil {
			fmt.Fprintf(&b, "no-key = %s\n", arr(f.SocksNoKey))
		}
	}
	if f.GatewayEnabled != nil || f.GatewayLAN != nil {
		b.WriteString("\n[gateway]\n")
		if f.GatewayEnabled != nil {
			fmt.Fprintf(&b, "enabled = %v\n", *f.GatewayEnabled)
		}
		if f.GatewayLAN != nil {
			fmt.Fprintf(&b, "lan = %s\n", arr(f.GatewayLAN))
		}
	}
	if f.MeshDir != "" || f.MeshFind != nil {
		b.WriteString("\n[mesh]\n")
	}
	if f.MeshFind != nil {
		fmt.Fprintf(&b, "find = %v\n", *f.MeshFind)
	}
	if f.MeshDir != "" {
		fmt.Fprintf(&b, "dir = %s\n", q(f.MeshDir))
	}
	if len(f.Lanes) > 0 {
		b.WriteString("\n[lanes]\n")
		names := make([]string, 0, len(f.Lanes))
		for n := range f.Lanes {
			names = append(names, n)
		}
		sort.Strings(names)
		for _, n := range names {
			fmt.Fprintf(&b, "%s = %s\n", n, q(strings.TrimSpace(f.Lanes[n])))
		}
	}
	if len(f.SocksKeys) > 0 {
		names := make([]string, 0, len(f.SocksKeys))
		for n := range f.SocksKeys {
			names = append(names, n)
		}
		sort.Strings(names)
		b.WriteString("\n[socks-keys]\n")
		for _, n := range names {
			fmt.Fprintf(&b, "%s = %s\n", n, q(f.SocksKeys[n]))
		}
	}
	if f.SubURL != "" || f.SubUpdated != "" || len(f.SubNodes) > 0 {
		b.WriteString("\n[subscription]\n")
		if f.SubURL != "" {
			fmt.Fprintf(&b, "url = %s\n", q(f.SubURL))
		}
		if f.SubUpdated != "" {
			fmt.Fprintf(&b, "updated = %s\n", q(f.SubUpdated))
		}
		if len(f.SubNodes) > 0 {
			fmt.Fprintf(&b, "nodes = %s\n", arr(f.SubNodes))
		}
	}
	return b.String()
}

// fieldsForUI turns raw fields into the shape index.html expects.
func fieldsForUI(raw rawFields, st panelState) map[string]any {
	data, _ := json.Marshal(raw)
	var m map[string]any
	_ = json.Unmarshal(data, &m)
	if m == nil {
		m = map[string]any{}
	}
	delete(m, "password")
	delete(m, "has_password")
	delete(m, "defaults")
	if raw.Nodes == nil {
		m["nodes"] = []string{}
	}
	if raw.Exits == nil {
		m["exits"] = []string{}
	}
	if raw.Direct == nil {
		m["direct"] = []string{}
	}
	if raw.RouteRules == nil {
		m["route_rules"] = []string{}
	}
	if raw.SubNodes == nil {
		m["sub_nodes"] = []string{}
	}
	lanes := raw.Lanes
	if lanes == nil {
		lanes = map[string]string{}
	}
	m["lanes"] = lanes

	specs := []nodeSpec{}
	if raw.NodeSpecs != nil {
		for _, n := range *raw.NodeSpecs {
			specs = append(specs, nodeSpec{
				Name: n.Name, Server: n.Server, Transport: n.Transport,
				SNI: n.SNI, Look: n.Look, Hello: n.Hello,
				Also: n.Also, Via: n.Via, IP: n.IP,
			})
		}
	} else {
		specs = specsFromNodes(raw.Nodes)
	}
	m["node_specs"] = specs

	namesOn := true
	if raw.NamesEnabled != nil {
		namesOn = *raw.NamesEnabled
	}
	m["names_enabled"] = namesOn
	streamsTCP := true
	if raw.StreamsTCP != nil {
		streamsTCP = *raw.StreamsTCP
	}
	m["streams_tcp"] = streamsTCP
	m["china_direct"] = raw.Domestic != "" && raw.Domestic != "none"
	m["route_mode"] = st.Mode
	if m["route_mode"] == nil || m["route_mode"] == "" {
		m["route_mode"] = "rule"
	}
	m["final_policy"] = "proxy"
	return m
}

func readConfigFile(path string) ([]byte, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	return b, nil
}
