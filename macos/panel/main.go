// Command yamabiko-panel is the local dashboard for the yamabiko 313.71 core.
//
// It serves the single-page UI on 127.0.0.1:9377 and talks to yamabiko over
// its unix control socket (the full API in 313.71+; the TCP control address is
// read-only). It also works while the core is stopped, editing the config file
// directly with the same field model as yamabiko's /config/fields.
package main

import (
	"bytes"
	"context"
	"embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
)

//go:embed index.html rules/groups/*.txt
var assets embed.FS

const panelVersion = "314.03-split1"

type ctlResult struct {
	code int
	body []byte
	ct   string
}

type savedRule struct {
	Domestic   string   `json:"domestic"`
	RouteRules []string `json:"route_rules"`
	Direct     []string `json:"direct"`
}

type panelState struct {
	Auto      bool       `json:"auto,omitempty"`
	Mode      string     `json:"mode,omitempty"`
	Seeded    bool       `json:"seeded,omitempty"`
	SavedRule *savedRule `json:"saved_rule,omitempty"`
}

type panel struct {
	control   string // TCP fallback, e.g. 127.0.0.1:9301 (read-only in 313.71)
	socket    string // unix control socket beside the config
	cfgPath   string
	allowTCP  bool
	unix      *http.Client
	tcp       *http.Client
	statePath string
	mu        sync.Mutex // serializes config/state edits
}

func normalizeControl(c string) string {
	c = strings.TrimSpace(c)
	if c == "" {
		c = "127.0.0.1:9301"
	}
	c = strings.TrimPrefix(c, "http://")
	c = strings.TrimPrefix(c, "https://")
	c = strings.TrimSuffix(c, "/")
	if strings.HasPrefix(c, ":") {
		c = "127.0.0.1" + c
	}
	if strings.HasPrefix(c, "0.0.0.0:") {
		c = "127.0.0.1:" + strings.TrimPrefix(c, "0.0.0.0:")
	}
	return c
}

var controlLineRe = regexp.MustCompile(`(?m)^\s*control\s*=\s*"([^"]*)"`)

// socketPath derives the unix control socket the 313.71 core opens beside its
// config (or names in control = "unix:...").
func socketPath(cfgPath, controlFlag string) string {
	dir := filepath.Dir(cfgPath)
	base := strings.TrimSuffix(filepath.Base(cfgPath), filepath.Ext(cfgPath)) + ".sock"
	ctl := ""
	if b, err := os.ReadFile(cfgPath); err == nil {
		// only top-level control: scan before the first table header
		top := string(b)
		if i := strings.Index(top, "\n["); i >= 0 {
			top = top[:i]
		}
		if m := controlLineRe.FindStringSubmatch(top); m != nil {
			ctl = strings.TrimSpace(m[1])
		}
	}
	if strings.HasPrefix(controlFlag, "unix:") {
		ctl = controlFlag
	}
	if strings.HasPrefix(ctl, "unix:") {
		p := strings.TrimPrefix(ctl, "unix:")
		if !filepath.IsAbs(p) {
			p = filepath.Join(dir, p)
		}
		return p
	}
	return filepath.Join(dir, base)
}

func newPanel(control, cfgPath string) *panel {
	p := &panel{control: normalizeControl(control), cfgPath: cfgPath}
	if cfgPath != "" {
		p.socket = socketPath(cfgPath, control)
		p.statePath = cfgPath + ".panel.json"
	}
	p.unix = &http.Client{Transport: &http.Transport{DisableKeepAlives: true, DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", p.socket)
	}}}
	p.tcp = &http.Client{Transport: &http.Transport{DisableKeepAlives: true}}
	// If the config explicitly sets control = "unix:...", the TCP address is not served.
	if cfgPath != "" {
		if b, err := os.ReadFile(cfgPath); err == nil {
			top := string(b)
			if i := strings.Index(top, "\n["); i >= 0 {
				top = top[:i]
			}
			if m := controlLineRe.FindStringSubmatch(top); m != nil && strings.HasPrefix(strings.TrimSpace(m[1]), "unix:") {
				p.allowTCP = false
			} else {
				p.allowTCP = true
			}
		} else {
			p.allowTCP = true
		}
	} else {
		p.allowTCP = true
	}
	return p
}

func (p *panel) callOnce(cli *http.Client, base, method, path string, body []byte, contentType string, timeout time.Duration) (ctlResult, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, method, base+path, bytes.NewReader(body))
	if err != nil {
		return ctlResult{}, err
	}
	if contentType != "" {
		req.Header.Set("Content-Type", contentType)
	}
	resp, err := cli.Do(req)
	if err != nil {
		return ctlResult{}, err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
	if err != nil {
		return ctlResult{}, err
	}
	return ctlResult{resp.StatusCode, b, resp.Header.Get("Content-Type")}, nil
}

// call talks to the core: unix socket first, then the read-only TCP address
// where the config keeps one.
func (p *panel) call(method, path string, body []byte, contentType string, timeout time.Duration) (ctlResult, error) {
	var lastErr error
	if p.socket != "" {
		res, err := p.callOnce(p.unix, "http://localhost", method, path, body, contentType, timeout)
		if err == nil {
			return res, nil
		}
		lastErr = err
	}
	if p.allowTCP && p.control != "" {
		res, err := p.callOnce(p.tcp, "http://"+p.control, method, path, body, contentType, timeout)
		if err == nil {
			return res, nil
		}
		if lastErr == nil {
			lastErr = err
		}
	}
	if lastErr == nil {
		lastErr = errors.New("no control address")
	}
	return ctlResult{}, lastErr
}

func ctlErr(res ctlResult) string {
	msg := strings.TrimSpace(string(res.body))
	if msg == "" {
		msg = http.StatusText(res.code)
	}
	return msg
}

func friendlyErr(msg string) string {
	if strings.Contains(msg, "nodes are not supported in socks mode") {
		return msg + "\n提示：当前配置启用了 SOCKS 代理模式（socks-listen），上游核心暂不支持在 SOCKS 模式下使用节点列表（nodes）。请改用 TUN 模式（tun-addr），或只在 SOCKS 模式下使用 exits。"
	}
	return msg
}

// ---------- state -----------------------------------------------------------

func (p *panel) loadState() panelState {
	st := panelState{}
	if p.statePath == "" {
		return st
	}
	if b, err := os.ReadFile(p.statePath); err == nil {
		_ = json.Unmarshal(b, &st)
	}
	if st.Mode == "" {
		st.Mode = "rule"
	}
	return st
}

func (p *panel) saveState(st panelState) error {
	if p.statePath == "" {
		return nil
	}
	b, _ := json.MarshalIndent(st, "", "  ")
	tmp := p.statePath + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, p.statePath)
}

// ---------- raw fields ------------------------------------------------------

func emptyRaw() rawFields {
	t := true
	return rawFields{
		Nodes: []string{}, Exits: []string{}, Lanes: map[string]string{},
		Tun: "yamabiko0", TunMTU: 1380, MTU: 1452, Transport: "udp",
		Window: "auto", Policy: "auto", Calibrate: true, PMTU: true,
		Keepalive: "15s", FECGen: 16, FECHARQ: true, Domestic: "cn",
		RouteIPv6: "block", DNS: []string{"1.1.1.1", "8.8.8.8"},
		Reorder: true, Paths: 1, AppsSmartDNS: "1.1.1.1",
		NamesEnabled: &t, StreamsTCP: &t,
	}
}

// runningSocks reports whether the core now running is the generated local
// proxy (socks) config rather than the main TUN config. Both share one unix
// control socket, so the running config text is what tells them apart.
func (p *panel) runningSocks() bool {
	res, err := p.call(http.MethodGet, "/config", nil, "", 2*time.Second)
	if err != nil || res.code != http.StatusOK {
		return false
	}
	return bytes.HasPrefix(bytes.TrimSpace(res.body), []byte("# yamabiko-socks.toml"))
}

func rawExitNames(raw rawFields) []string {
	names := []string{}
	if len(raw.Nodes) > 0 {
		for _, n := range specsFromNodes(raw.Nodes) {
			names = append(names, n.Name)
		}
		return names
	}
	for _, e := range raw.Exits {
		name := strings.TrimSpace(strings.SplitN(e, "=", 2)[0])
		if name != "" {
			names = append(names, name)
		}
	}
	return names
}

// loadRaw reads the config through the core when it is up, else parses the
// file directly. online says which one was used. In local-proxy (socks) mode
// the UI always edits the main config, never the generated socks config.
func (p *panel) loadRaw() (rawFields, bool, error) {
	if p.runningSocks() {
		b, rerr := os.ReadFile(p.cfgPath)
		if rerr != nil {
			if os.IsNotExist(rerr) {
				return emptyRaw(), false, nil
			}
			return rawFields{}, false, rerr
		}
		raw, perr := fieldsFromTOML(b)
		if perr != nil {
			return rawFields{}, false, fmt.Errorf("解析配置文件失败：%w", perr)
		}
		return raw, false, nil
	}
	res, err := p.call(http.MethodGet, "/config/fields", nil, "", 5*time.Second)
	if err == nil {
		if res.code != http.StatusOK {
			return rawFields{}, true, fmt.Errorf("读取配置失败：%s", ctlErr(res))
		}
		var raw rawFields
		if err := json.Unmarshal(res.body, &raw); err != nil {
			return rawFields{}, true, fmt.Errorf("解析配置失败：%w", err)
		}
		if raw.Nodes == nil {
			raw.Nodes = []string{}
		}
		if raw.Lanes == nil {
			raw.Lanes = map[string]string{}
		}
		return raw, true, nil
	}
	// Offline: parse the file.
	b, rerr := os.ReadFile(p.cfgPath)
	if rerr != nil {
		if os.IsNotExist(rerr) {
			return emptyRaw(), false, nil
		}
		return rawFields{}, false, rerr
	}
	raw, perr := fieldsFromTOML(b)
	if perr != nil {
		return rawFields{}, false, fmt.Errorf("解析配置文件失败：%w", perr)
	}
	return raw, false, nil
}

// saveRaw writes fields through the core when reachable, else composes and
// replaces the config file. It returns whether the offline path was used.
func (p *panel) saveRaw(raw rawFields, wasOnline bool) (offline bool, msg string, err error) {
	raw.NodeSpecs = nil
	raw.LookCut = nil
	if wasOnline {
		body, _ := json.Marshal(raw)
		res, cerr := p.call(http.MethodPost, "/config/fields", body, "application/json", 15*time.Second)
		if cerr == nil {
			if res.code != http.StatusOK {
				return false, "", fmt.Errorf("%s", friendlyErr(ctlErr(res)))
			}
			return false, "设置已保存并生效。", nil
		}
		// Core disappeared between read and write: fall through to the file.
	}
	if raw.Password == "" {
		if b, rerr := os.ReadFile(p.cfgPath); rerr == nil {
			if cur, perr := fieldsFromTOML(b); perr == nil {
				raw.Password = cur.Password
			}
		}
	}
	text := composeTOML(raw, raw.Password)
	if err := writeFileAtomic(p.cfgPath, []byte(text), 0o600); err != nil {
		return true, "", err
	}
	if p.runningSocks() {
		return true, "设置已保存到主配置；本地代理模式请重启核心后生效。", nil
	}
	return true, "设置已保存（核心未运行，已离线保存到配置文件，启动/重启 TsuBasa 后生效）。", nil
}

func writeFileAtomic(path string, data []byte, mode os.FileMode) error {
	if st, err := os.Stat(path); err == nil {
		mode = st.Mode().Perm()
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp := path + ".tmp-panel"
	if err := os.WriteFile(tmp, data, mode); err != nil {
		return err
	}
	_ = os.Chmod(tmp, mode)
	return os.Rename(tmp, path)
}

// ---------- action results --------------------------------------------------

type actionResult struct {
	OK      bool   `json:"ok"`
	Message string `json:"message"`
	Pending bool   `json:"pending,omitempty"`
}

func unreachable(err error) (actionResult, int) {
	return actionResult{OK: false, Message: "无法连接 yamabiko 控制接口：" + err.Error()}, http.StatusBadGateway
}

// ---------- default online rules -------------------------------------------

var ruleGroups = []struct {
	Slug       string
	Action     string
	Selectable bool
}{
	{"global-reject", "REJECT", false},
	{"app-purify", "REJECT", false},
	{"honor-of-kings", "王者荣耀国际服", true},
	{"global-direct", "DIRECT", false},
	{"microsoft", "微软服务", true},
	{"apple", "苹果服务", true},
	{"telegram", "电报信息", true},
	{"openai", "OpenAI", true},
	{"antigravity", "Antigravity", true},
	{"youtube", "油管视频", true},
	{"netflix", "奈飞视频", true},
	{"tiktok", "TikTok", true},
	{"foreign-media", "国外媒体", true},
}

func groupText(slug string, remote bool) (string, bool) {
	if remote {
		client := &http.Client{Timeout: 8 * time.Second}
		u := "https://raw.githubusercontent.com/ryty1/tsuxray/main/rules/groups/" + slug + ".txt"
		if resp, err := client.Get(u); err == nil {
			defer resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				if b, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20)); err == nil && len(b) > 0 {
					return string(b), true
				}
			}
		}
	}
	if b, err := assets.ReadFile("rules/groups/" + slug + ".txt"); err == nil {
		return string(b), false
	}
	return "", false
}

func groupRules(slug, target string, text string) []string {
	var out []string
	for _, raw := range strings.Split(text, "\n") {
		line := strings.TrimSpace(raw)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		parts := strings.Split(line, ",")
		if len(parts) < 2 {
			continue
		}
		kind := strings.ToUpper(strings.TrimSpace(parts[0]))
		value := strings.ToLower(strings.TrimSpace(parts[1]))
		if value == "" {
			continue
		}
		switch kind {
		case "DOMAIN":
			out = append(out, "domain,"+value+","+target)
		case "DOMAIN-SUFFIX":
			out = append(out, "suffix,"+value+","+target)
		case "DOMAIN-KEYWORD":
			out = append(out, "keyword,"+value+","+target)
		case "IP-CIDR", "IP-CIDR6":
			if target == "direct" && strings.Contains(value, ":") {
				continue
			}
			out = append(out, "cidr,"+value+","+target)
		default:
			// GEOIP / GEOSITE: no yamabiko rule line (domestic = "cn" covers GEOIP,CN)
		}
	}
	return out
}

// applyDefaults writes the online group lanes and rules, keeping existing lane
// choices and appending custom rules after the built-in ones.
func applyDefaults(raw *rawFields, remote bool) (rules int, groups int, fromRemote bool) {
	nodeNames := map[string]bool{}
	for _, l := range raw.Nodes {
		if n, ok := parseTsubasaLink(l); ok {
			nodeNames[n.Name] = true
		}
	}
	if len(nodeNames) == 0 {
		return 0, 0, false
	}
	lanes := raw.Lanes
	if lanes == nil {
		lanes = map[string]string{}
	}
	// Existing selections are kept; new selectable groups default to follow-home
	// (proxy), except Apple which defaults direct.
	for _, g := range ruleGroups {
		if !g.Selectable {
			continue
		}
		v := strings.TrimSpace(lanes[g.Slug])
		if v != "" {
			lanes[g.Slug] = v
			continue
		}
		if g.Slug == "apple" {
			lanes[g.Slug] = "direct"
		} else {
			lanes[g.Slug] = "proxy"
		}
	}
	// Build set of built-in (kind,value) to avoid re-appending stale duplicates.
	// same kind+value only keeps the first rule (top-down first-match): this removes
	// cross-group duplicates and makes yamabiko (later same suffix wins) consistent.
	builtin := map[string]bool{}
	seen := map[string]bool{}
	seenKey := map[string]bool{}
	var outRules []string
	groupCount := 0
	fromRemote = false
	for _, g := range ruleGroups {
		text, rem := groupText(g.Slug, remote)
		if rem {
			fromRemote = true
		}
		if strings.TrimSpace(text) == "" {
			continue
		}
		groupCount++
		target := "block"
		switch {
		case g.Action == "DIRECT":
			target = "direct"
		case g.Action == "REJECT":
			target = "block"
		case g.Selectable:
			target = g.Slug
		}
		for _, line := range groupRules(g.Slug, target, text) {
			parts := strings.SplitN(line, ",", 3)
			if len(parts) >= 2 {
				key := strings.ToLower(parts[0]) + "," + strings.ToLower(parts[1])
				builtin[key] = true
				if seenKey[key] {
					continue
				}
				seenKey[key] = true
			}
			if !seen[line] {
				seen[line] = true
				outRules = append(outRules, line)
			}
		}
	}
	// Append custom rules from the previous config that are not part of a group.
	for _, line := range raw.RouteRules {
		line = strings.TrimSpace(line)
		if line == "" || seen[line] {
			continue
		}
		parts := strings.SplitN(line, ",", 3)
		if len(parts) >= 2 {
			key := strings.ToLower(parts[0]) + "," + strings.ToLower(parts[1])
			if builtin[key] || seenKey[key] {
				continue // old copy/duplicate of a built-in or earlier custom rule
			}
			seenKey[key] = true
		}
		seen[line] = true
		outRules = append(outRules, line)
	}
	raw.Lanes = lanes
	raw.RouteRules = outRules
	if strings.TrimSpace(raw.Domestic) == "" {
		raw.Domestic = "cn"
	}
	return len(outRules), groupCount, fromRemote
}

func (p *panel) ensureDefaults() {
	p.mu.Lock()
	defer p.mu.Unlock()
	st := p.loadState()
	if st.Seeded {
		return
	}
	raw, online, err := p.loadRaw()
	if err != nil {
		return
	}
	if len(raw.Nodes) == 0 {
		return
	}
	// Seed only when the config does not already look configured.
	if len(raw.RouteRules) > 0 && len(raw.Lanes) > 0 {
		st.Seeded = true
		_ = p.saveState(st)
		return
	}
	n, groups, _ := applyDefaults(&raw, false)
	if groups == 0 {
		return
	}
	if _, _, err := p.saveRaw(raw, online); err != nil {
		log.Printf("yamabiko-panel: seed defaults: %v", err)
		return
	}
	st.Seeded = true
	_ = p.saveState(st)
	log.Printf("yamabiko-panel: 已写入默认策略组与分流规则（%d 组，%d 条，重启核心后生效）", groups, n)
}

// ---------- auto fastest node ----------------------------------------------

func (p *panel) autoLoop(ctx context.Context) {
	t := time.NewTicker(60 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
		p.autoOnce()
	}
}

func (p *panel) autoOnce() {
	p.mu.Lock()
	st := p.loadState()
	p.mu.Unlock()
	if !st.Auto {
		return
	}
	res, err := p.call(http.MethodGet, "/nodes", nil, "", 25*time.Second)
	if err != nil || res.code != http.StatusOK {
		return
	}
	var nodes []struct {
		Name  string  `json:"name"`
		OK    bool    `json:"ok"`
		RTTms float64 `json:"rtt_ms"`
	}
	if json.Unmarshal(res.body, &nodes) != nil {
		return
	}
	sres, err := p.call(http.MethodGet, "/status", nil, "", 3*time.Second)
	if err != nil || sres.code != http.StatusOK {
		return
	}
	var status struct {
		Active string `json:"active"`
	}
	_ = json.Unmarshal(sres.body, &status)
	var bestName string
	bestRTT := 0.0
	activeOK := false
	activeRTT := 0.0
	for _, n := range nodes {
		if n.OK && (bestName == "" || n.RTTms < bestRTT) {
			bestName, bestRTT = n.Name, n.RTTms
		}
		if n.Name == status.Active {
			activeOK = n.OK
			activeRTT = n.RTTms
		}
	}
	if bestName == "" || bestName == status.Active {
		return
	}
	if activeOK && activeRTT > 0 && bestRTT > activeRTT*0.7 {
		return
	}
	_, _ = p.call(http.MethodPost, "/switch?exit="+url.QueryEscape(bestName), nil, "", 45*time.Second)
}

// ---------- HTTP handlers ---------------------------------------------------

func allowedHost(hostport string) bool {
	host, _, err := net.SplitHostPort(hostport)
	if err != nil {
		host = hostport
	}
	switch strings.ToLower(host) {
	case "127.0.0.1", "localhost", "::1":
		return true
	}
	return false
}

func (p *panel) guard(h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !allowedHost(r.Host) {
			http.Error(w, "panel is loopback-only", http.StatusForbidden)
			return
		}
		if origin := r.Header.Get("Origin"); origin != "" {
			u, err := url.Parse(origin)
			if err != nil || !allowedHost(u.Host) {
				http.Error(w, "cross-origin request refused", http.StatusForbidden)
				return
			}
		}
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			if r.Header.Get("X-Yamabiko-Panel") != "1" {
				http.Error(w, "missing X-Yamabiko-Panel header", http.StatusForbidden)
				return
			}
		}
		h(w, r)
	}
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func (p *panel) proxyGET(w http.ResponseWriter, path string, timeout time.Duration) bool {
	res, err := p.call(http.MethodGet, path, nil, "", timeout)
	if err != nil {
		writeJSON(w, http.StatusBadGateway, map[string]string{
			"error": "无法连接 yamabiko 控制接口：" + err.Error(),
		})
		return false
	}
	if res.code != http.StatusOK {
		writeJSON(w, res.code, map[string]string{"error": ctlErr(res)})
		return false
	}
	ct := res.ct
	if ct == "" {
		if json.Valid(res.body) {
			ct = "application/json; charset=utf-8"
		} else {
			ct = "text/plain; charset=utf-8"
		}
	}
	w.Header().Set("Content-Type", ct)
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(res.body)
	return true
}

func decodeParams(r *http.Request) (map[string]any, error) {
	ct := strings.ToLower(r.Header.Get("Content-Type"))
	if strings.HasPrefix(ct, "application/json") {
		b, err := io.ReadAll(io.LimitReader(r.Body, 1<<20))
		if err != nil {
			return nil, err
		}
		dec := json.NewDecoder(bytes.NewReader(b))
		dec.UseNumber()
		var m map[string]any
		if err := dec.Decode(&m); err != nil {
			return nil, err
		}
		if m == nil {
			m = map[string]any{}
		}
		return m, nil
	}
	if err := r.ParseForm(); err != nil {
		return nil, err
	}
	m := make(map[string]any, len(r.Form))
	for k, vs := range r.Form {
		if len(vs) == 1 {
			m[k] = vs[0]
		} else {
			arr := make([]any, len(vs))
			for i, v := range vs {
				arr[i] = v
			}
			m[k] = arr
		}
	}
	return m, nil
}

func stringParam(m map[string]any, key string) string {
	switch v := m[key].(type) {
	case string:
		return v
	case []any:
		if len(v) > 0 {
			if s, ok := v[0].(string); ok {
				return s
			}
		}
	}
	return ""
}

func collectLinks(m map[string]any) []string {
	var out []string
	add := func(v any) {
		switch x := v.(type) {
		case string:
			out = append(out, x)
		case []any:
			for _, e := range x {
				if s, ok := e.(string); ok {
					out = append(out, s)
				}
			}
		case []string:
			out = append(out, x...)
		}
	}
	add(m["links"])
	add(m["link"])
	return out
}

func (p *panel) offlineStatus() map[string]any {
	raw, _, err := p.loadRaw()
	names := []string{}
	if err == nil {
		names = rawExitNames(raw)
		return map[string]any{"active": raw.Active, "exits": names, "offline": true, "stats": map[string]any{}}
	}
	return map[string]any{"active": "", "exits": names, "offline": true, "stats": map[string]any{}}
}

func (p *panel) switchTo(name, lane string) (actionResult, int) {
	name = strings.TrimSpace(name)
	lane = strings.ToLower(strings.TrimSpace(lane))
	if name == "" {
		return actionResult{OK: false, Message: "请选择要切换的节点/出口。"}, http.StatusBadRequest
	}
	if p.runningSocks() {
		p.mu.Lock()
		raw, _, lerr := p.loadRaw()
		if lerr != nil {
			p.mu.Unlock()
			return actionResult{OK: false, Message: "读取主配置失败：" + lerr.Error()}, http.StatusBadGateway
		}
		if lane != "" {
			if raw.Lanes == nil {
				raw.Lanes = map[string]string{}
			}
			raw.Lanes[lane] = name
		} else {
			raw.Active = name
		}
		_, _, serr := p.saveRaw(raw, false)
		p.mu.Unlock()
		if serr != nil {
			return actionResult{OK: false, Message: "保存失败：" + serr.Error()}, http.StatusBadGateway
		}
		if lane != "" {
			return actionResult{OK: true, Pending: true, Message: fmt.Sprintf("已把策略组 %s 设为 %s（本地代理模式重启核心后生效）。", lane, name)}, http.StatusOK
		}
		return actionResult{OK: true, Pending: true, Message: fmt.Sprintf("已选择 %s 作为默认节点（本地代理模式重启核心后生效）。", name)}, http.StatusOK
	}
	path := "/switch?exit=" + url.QueryEscape(name)
	if lane != "" {
		path += "&lane=" + url.QueryEscape(lane)
	}
	res, err := p.call(http.MethodPost, path, nil, "", 45*time.Second)
	if err != nil {
		// Offline: record the choice in the config file.
		p.mu.Lock()
		defer p.mu.Unlock()
		raw, _, lerr := p.loadRaw()
		if lerr != nil {
			return unreachable(err)
		}
		if lane != "" {
			if raw.Lanes == nil {
				raw.Lanes = map[string]string{}
			}
			raw.Lanes[lane] = name
			if _, _, serr := p.saveRaw(raw, false); serr != nil {
				return actionResult{OK: false, Message: "保存失败：" + serr.Error()}, http.StatusBadGateway
			}
			return actionResult{OK: true, Pending: true, Message: fmt.Sprintf("已把策略组 %s 设为 %s（核心未运行，启动后生效）。", lane, name)}, http.StatusOK
		}
		raw.Active = name
		if _, _, serr := p.saveRaw(raw, false); serr != nil {
			return actionResult{OK: false, Message: "保存失败：" + serr.Error()}, http.StatusBadGateway
		}
		return actionResult{OK: true, Pending: true, Message: fmt.Sprintf("已选择 %s 作为起始节点（核心未运行，启动 TsuBasa 后生效）。", name)}, http.StatusOK
	}
	switch res.code {
	case http.StatusOK:
		var st struct {
			Active string `json:"active"`
		}
		_ = json.Unmarshal(res.body, &st)
		active := st.Active
		if active == "" {
			active = name
		}
		if lane != "" {
			return actionResult{OK: true, Message: fmt.Sprintf("已把策略组 %s 切换到 %s。", lane, name)}, http.StatusOK
		}
		return actionResult{OK: true, Message: fmt.Sprintf("已切换到 %s（当前：%s）。", name, active)}, http.StatusOK
	case http.StatusAccepted:
		return actionResult{OK: true, Pending: true, Message: fmt.Sprintf("已选择 %s 作为起始节点，需要重启 TsuBasa 后才会生效。", name)}, http.StatusOK
	default:
		return actionResult{OK: false, Message: "切换失败：" + ctlErr(res)}, http.StatusBadGateway
	}
}

func (p *panel) addNodes(rawLinks []string) (actionResult, int) {
	var links []string
	for _, raw := range rawLinks {
		raw = strings.ReplaceAll(raw, "\r", "\n")
		for _, line := range strings.Split(raw, "\n") {
			line = strings.TrimSpace(line)
			if line == "" {
				continue
			}
			if !strings.HasPrefix(line, "tsubasa://") {
				return actionResult{OK: false, Message: "链接格式不对（应以 tsubasa:// 开头）：" + line}, http.StatusBadRequest
			}
			if _, ok := parseTsubasaLink(line); !ok {
				return actionResult{OK: false, Message: "链接格式不对：" + line}, http.StatusBadRequest
			}
			links = append(links, line)
		}
	}
	if len(links) == 0 {
		return actionResult{OK: false, Message: "请粘贴至少一条 tsubasa:// 节点链接。"}, http.StatusBadRequest
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	raw, online, err := p.loadRaw()
	if err != nil {
		return actionResult{OK: false, Message: "读取配置失败：" + err.Error()}, http.StatusBadGateway
	}
	seen := map[string]bool{}
	for _, s := range raw.Nodes {
		seen[s] = true
	}
	added := 0
	for _, l := range links {
		if seen[l] {
			continue
		}
		seen[l] = true
		raw.Nodes = append(raw.Nodes, l)
		added++
	}
	if added == 0 {
		return actionResult{OK: true, Message: "链接已存在，没有新增节点。"}, http.StatusOK
	}
	if raw.Active == "" {
		if n, ok := parseTsubasaLink(links[0]); ok {
			raw.Active = n.Name
		}
	}
	_, _, serr := p.saveRaw(raw, online)
	if serr != nil {
		return actionResult{OK: false, Message: "保存失败：" + friendlyErr(serr.Error())}, http.StatusBadGateway
	}
	return actionResult{OK: true, Message: fmt.Sprintf("已添加 %d 个节点（共 %d 个）。新节点已保存。", added, len(raw.Nodes))}, http.StatusOK
}

func (p *panel) setSubscription(urlStr string) (actionResult, int) {
	urlStr = strings.TrimSpace(urlStr)
	if urlStr != "" && !strings.HasPrefix(urlStr, "http://") && !strings.HasPrefix(urlStr, "https://") {
		return actionResult{OK: false, Message: "订阅地址应以 http:// 或 https:// 开头。"}, http.StatusBadRequest
	}
	path := "/subscription"
	if urlStr != "" {
		path = "/subscription?url=" + url.QueryEscape(urlStr)
	}
	if !p.runningSocks() {
		res, err := p.call(http.MethodPost, path, nil, "", 35*time.Second)
		if err == nil {
			if res.code != http.StatusOK {
				return actionResult{OK: false, Message: "更新订阅失败：" + friendlyErr(ctlErr(res))}, http.StatusBadGateway
			}
			note := ctlErr(res)
			msg := "订阅已更新。"
			if m := regexp.MustCompile(`(\d+) nodes from the subscription, (\d+) in all`).FindStringSubmatch(note); m != nil {
				msg = fmt.Sprintf("订阅已更新：来自订阅的 %s 个节点，当前共 %s 个节点。", m[1], m[2])
			}
			return actionResult{OK: true, Message: msg}, http.StatusOK
		}
	}
	// Offline or local-proxy mode: save the URL and fetch the subscription ourselves.
	p.mu.Lock()
	defer p.mu.Unlock()
	raw, _, lerr := p.loadRaw()
	if lerr != nil {
		return actionResult{OK: false, Message: "读取配置失败：" + lerr.Error()}, http.StatusBadGateway
	}
	if urlStr == "" {
		urlStr = raw.SubURL
	}
	if urlStr == "" {
		return actionResult{OK: false, Message: "请先填写订阅地址。"}, http.StatusBadRequest
	}
	client := &http.Client{Timeout: 15 * time.Second}
	resp, ferr := client.Get(urlStr)
	if ferr != nil {
		return actionResult{OK: false, Message: "更新订阅失败：" + ferr.Error()}, http.StatusBadGateway
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if resp.StatusCode != http.StatusOK {
		return actionResult{OK: false, Message: fmt.Sprintf("更新订阅失败：HTTP %d", resp.StatusCode)}, http.StatusBadGateway
	}
	text := strings.TrimSpace(string(body))
	if dec, err := base64.StdEncoding.DecodeString(text); err == nil {
		text = string(dec)
	} else if dec, err := base64.RawStdEncoding.DecodeString(text); err == nil {
		text = string(dec)
	}
	var newNodes []string
	for _, line := range strings.FieldsFunc(text, func(r rune) bool { return r == '\n' || r == '\r' }) {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "tsubasa://") {
			if _, ok := parseTsubasaLink(line); ok {
				newNodes = append(newNodes, line)
			}
		}
	}
	if len(newNodes) == 0 {
		return actionResult{OK: false, Message: "更新订阅失败：没有找到 tsubasa:// 节点。"}, http.StatusBadGateway
	}
	// Replace nodes that came from the previous subscription; keep manual ones.
	oldSub := map[string]bool{}
	for _, l := range raw.SubNodes {
		oldSub[l] = true
	}
	var kept []string
	for _, l := range raw.Nodes {
		if !oldSub[l] {
			kept = append(kept, l)
		}
	}
	raw.Nodes = append(kept, newNodes...)
	raw.SubNodes = newNodes
	raw.SubURL = urlStr
	raw.SubUpdated = time.Now().UTC().Format(time.RFC3339)
	if _, _, serr := p.saveRaw(raw, false); serr != nil {
		return actionResult{OK: false, Message: "保存订阅失败：" + serr.Error()}, http.StatusBadGateway
	}
	return actionResult{OK: true, Message: fmt.Sprintf("订阅已更新：来自订阅的 %d 个节点，当前共 %d 个节点（已离线保存）。", len(newNodes), len(raw.Nodes))}, http.StatusOK
}

func (p *panel) logPath() string {
	if v := strings.TrimSpace(os.Getenv("YAMABIKO_LOG")); v != "" {
		return v
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, "Library", "Logs", "Yamabiko", "yamabiko.log")
}

func (p *panel) logs(after int) map[string]any {
	b, err := os.ReadFile(p.logPath())
	if err != nil {
		return map[string]any{"last": 0, "lines": []any{}}
	}
	rawLines := strings.Split(strings.TrimRight(string(b), "\n"), "\n")
	if len(rawLines) > 1000 {
		rawLines = rawLines[len(rawLines)-1000:]
	}
	type line struct {
		N    int    `json:"n"`
		Text string `json:"text"`
	}
	out := make([]line, 0, len(rawLines))
	for i, s := range rawLines {
		n := i + 1
		if after > 0 && n <= after {
			continue
		}
		out = append(out, line{N: n, Text: s})
	}
	return map[string]any{"last": len(rawLines), "lines": out}
}

func (p *panel) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/", p.guard(p.page))
	mux.HandleFunc("/api/health", p.guard(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{"ok": true})
	}))
	mux.HandleFunc("/api/status", p.guard(func(w http.ResponseWriter, r *http.Request) {
		res, err := p.call(http.MethodGet, "/status", nil, "", 3*time.Second)
		if err != nil || res.code != http.StatusOK {
			writeJSON(w, http.StatusOK, p.offlineStatus())
			return
		}
		if p.runningSocks() {
			// Show every configured node from the main config, with the active
			// one from the main config, not the single generated socks exit.
			var m map[string]any
			if json.Unmarshal(res.body, &m) == nil {
				if raw, _, lerr := p.loadRaw(); lerr == nil {
					if names := rawExitNames(raw); len(names) > 0 {
						m["exits"] = names
					}
					if raw.Active != "" {
						m["active"] = raw.Active
					}
				}
				writeJSON(w, http.StatusOK, m)
				return
			}
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(res.body)
	}))
	mux.HandleFunc("/api/nodes", p.guard(func(w http.ResponseWriter, r *http.Request) {
		// 313.71 + core patch: socks config now carries all nodes, so the core
		// probes every node over UDP for both TUN and local-proxy modes.
		if !p.proxyGET(w, "/nodes", 25*time.Second) {
			// core down: an empty list keeps the offline UI working
		}
	}))
	mux.HandleFunc("/api/auto", p.guard(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			st := p.loadState()
			writeJSON(w, http.StatusOK, map[string]any{"enabled": st.Auto, "message": ""})
		case http.MethodPost:
			params, err := decodeParams(r)
			if err != nil {
				writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "请求格式错误：" + err.Error()})
				return
			}
			enabled, _ := params["enabled"].(bool)
			p.mu.Lock()
			st := p.loadState()
			st.Auto = enabled
			err = p.saveState(st)
			p.mu.Unlock()
			if err != nil {
				writeJSON(w, http.StatusInternalServerError, actionResult{OK: false, Message: "保存失败：" + err.Error()})
				return
			}
			msg := "已关闭自动选择最快节点。"
			if enabled {
				msg = "已开启自动选择最快节点（每分钟探测一次）。"
			}
			writeJSON(w, http.StatusOK, actionResult{OK: true, Message: msg})
		default:
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		}
	}))
	mux.HandleFunc("/api/fields", p.guard(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			raw, _, err := p.loadRaw()
			if err != nil {
				writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
				return
			}
			writeJSON(w, http.StatusOK, fieldsForUI(raw, p.loadState()))
		case http.MethodPost:
			b, err := io.ReadAll(io.LimitReader(r.Body, 1<<20+1))
			if err != nil {
				writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "读取请求失败：" + err.Error()})
				return
			}
			if len(b) > 1<<20 {
				writeJSON(w, http.StatusRequestEntityTooLarge, actionResult{OK: false, Message: "请求超过 1 MB 上限。"})
				return
			}
			var in uiIncoming
			if err := json.Unmarshal(b, &in); err != nil {
				writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "请求格式错误：" + err.Error()})
				return
			}
			p.mu.Lock()
			defer p.mu.Unlock()
			cur, online, lerr := p.loadRaw()
			if lerr != nil {
				writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "读取配置失败：" + lerr.Error()})
				return
			}
			merged := in.rawFields
			merged.Password = cur.Password
			merged.HasPassword = cur.HasPassword
			merged.NodeSpecs = nil
			merged.LookCut = nil
			if merged.Nodes == nil {
				merged.Nodes = []string{}
			}
			for _, l := range merged.Nodes {
				if _, ok := parseTsubasaLink(l); !ok {
					writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "节点链接格式不对：" + l})
					return
				}
			}
			_, msg, serr := p.saveRaw(merged, online)
			if serr != nil {
				writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "保存设置失败：" + friendlyErr(serr.Error())})
				return
			}
			writeJSON(w, http.StatusOK, actionResult{OK: true, Message: msg})
		default:
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		}
	}))
	mux.HandleFunc("/api/switch", p.guard(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		params, err := decodeParams(r)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "请求格式错误：" + err.Error()})
			return
		}
		res, code := p.switchTo(stringParam(params, "name"), stringParam(params, "lane"))
		writeJSON(w, code, res)
	}))
	mux.HandleFunc("/api/mode", p.guard(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		params, err := decodeParams(r)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "请求格式错误：" + err.Error()})
			return
		}
		mode := strings.ToLower(strings.TrimSpace(stringParam(params, "mode")))
		if mode != "rule" && mode != "global" && mode != "direct" {
			writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "未知模式：" + mode})
			return
		}
		p.mu.Lock()
		defer p.mu.Unlock()
		raw, online, lerr := p.loadRaw()
		if lerr != nil {
			writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "读取配置失败：" + lerr.Error()})
			return
		}
		st := p.loadState()
		if st.Mode == "" {
			st.Mode = "rule"
		}
		if st.Mode == mode {
			writeJSON(w, http.StatusOK, actionResult{OK: true, Message: ""})
			return
		}
		saveCurrent := func() {
			if st.SavedRule == nil {
				st.SavedRule = &savedRule{
					Domestic:   raw.Domestic,
					RouteRules: append([]string{}, raw.RouteRules...),
					Direct:     append([]string{}, raw.Direct...),
				}
			}
		}
		switch mode {
		case "global":
			saveCurrent()
			raw.Domestic = "none"
			raw.RouteRules = []string{}
			var direct []string
			for _, d := range raw.Direct {
				if strings.TrimSpace(d) != "0.0.0.0/0" {
					direct = append(direct, d)
				}
			}
			raw.Direct = direct
		case "direct":
			saveCurrent()
			raw.Domestic = "none"
			raw.RouteRules = []string{}
			hasAll := false
			for _, d := range raw.Direct {
				if strings.TrimSpace(d) == "0.0.0.0/0" {
					hasAll = true
				}
			}
			if !hasAll {
				raw.Direct = append(raw.Direct, "0.0.0.0/0")
			}
		case "rule":
			if st.SavedRule != nil {
				raw.Domestic = st.SavedRule.Domestic
				raw.RouteRules = st.SavedRule.RouteRules
				raw.Direct = st.SavedRule.Direct
				st.SavedRule = nil
			}
		}
		st.Mode = mode
		if _, _, serr := p.saveRaw(raw, online); serr != nil {
			writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "保存失败：" + serr.Error()})
			return
		}
		_ = p.saveState(st)
		labels := map[string]string{"rule": "规则分流", "global": "全局代理", "direct": "全局直连"}
		writeJSON(w, http.StatusOK, actionResult{OK: true, Message: "已切换为" + labels[mode] + "模式。"})
	}))
	mux.HandleFunc("/api/nodes/add", p.guard(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		params, err := decodeParams(r)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "请求格式错误：" + err.Error()})
			return
		}
		res, code := p.addNodes(collectLinks(params))
		writeJSON(w, code, res)
	}))
	mux.HandleFunc("/api/subscription", p.guard(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			if p.runningSocks() || !p.proxyGET(w, "/subscription", 10*time.Second) {
				// offline / local proxy: report what the main config remembers
				raw, _, _ := p.loadRaw()
				writeJSON(w, http.StatusOK, map[string]any{"url": raw.SubURL, "updated": raw.SubUpdated, "nodes": len(raw.SubNodes)})
			}
		case http.MethodPost:
			params, err := decodeParams(r)
			if err != nil {
				writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "请求格式错误：" + err.Error()})
				return
			}
			res, code := p.setSubscription(stringParam(params, "url"))
			writeJSON(w, code, res)
		default:
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		}
	}))
	mux.HandleFunc("/api/connections", p.guard(func(w http.ResponseWriter, r *http.Request) {
		res, err := p.call(http.MethodGet, "/connections", nil, "", 12*time.Second)
		if err != nil || res.code != http.StatusOK {
			writeJSON(w, http.StatusOK, []any{})
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(res.body)
	}))
	mux.HandleFunc("/api/logs", p.guard(func(w http.ResponseWriter, r *http.Request) {
		after := 0
		if s := r.URL.Query().Get("after"); s != "" {
			_, _ = fmt.Sscanf(s, "%d", &after)
		}
		writeJSON(w, http.StatusOK, p.logs(after))
	}))
	mux.HandleFunc("/api/config", p.guard(func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			if !p.runningSocks() {
				res, err := p.call(http.MethodGet, "/config", nil, "", 10*time.Second)
				if err == nil && res.code == http.StatusOK {
					w.Header().Set("Content-Type", "text/plain; charset=utf-8")
					w.Header().Set("Cache-Control", "no-store")
					_, _ = w.Write(res.body)
					return
				}
			}
			b, rerr := os.ReadFile(p.cfgPath)
			if rerr != nil {
				writeJSON(w, http.StatusBadGateway, map[string]string{"error": "读取配置失败：" + rerr.Error()})
				return
			}
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
			w.Header().Set("Cache-Control", "no-store")
			_, _ = w.Write(b)
		case http.MethodPost:
			b, err := io.ReadAll(io.LimitReader(r.Body, 1<<20+1))
			if err != nil {
				writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "读取请求失败：" + err.Error()})
				return
			}
			if len(b) > 1<<20 {
				writeJSON(w, http.StatusRequestEntityTooLarge, actionResult{OK: false, Message: "配置超过 1 MB 上限。"})
				return
			}
			if !p.runningSocks() {
				res, cerr := p.call(http.MethodPost, "/config", b, "text/plain; charset=utf-8", 10*time.Second)
				if cerr == nil {
					if res.code != http.StatusOK {
						writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "保存失败：" + friendlyErr(ctlErr(res))})
						return
					}
					writeJSON(w, http.StatusOK, actionResult{OK: true, Message: "配置已保存并生效。"})
					return
				}
			}
			// offline: parse check, then write
			if _, perr := fieldsFromTOML(b); perr != nil {
				writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "配置格式错误：" + perr.Error()})
				return
			}
			if werr := writeFileAtomic(p.cfgPath, b, 0o600); werr != nil {
				writeJSON(w, http.StatusInternalServerError, actionResult{OK: false, Message: "保存失败：" + werr.Error()})
				return
			}
			if p.runningSocks() {
				writeJSON(w, http.StatusOK, actionResult{OK: true, Message: "配置已保存到主配置；本地代理模式请重启核心后生效。"})
			} else {
				writeJSON(w, http.StatusOK, actionResult{OK: true, Message: "配置已保存（核心未运行，启动/重启 TsuBasa 后生效）。"})
			}
		default:
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		}
	}))
	// ---- Mesh（多 VPS / 自有机器组网，仅 TUN 适配器模式可用）----
	mux.HandleFunc("/api/mesh", p.guard(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		res, err := p.call(http.MethodGet, "/mesh", nil, "", 6*time.Second)
		if err != nil || res.code != http.StatusOK {
			raw, _, _ := p.loadRaw()
			state := "offline"
			if strings.TrimSpace(raw.MeshDir) != "" {
				state = "configured"
			}
			writeJSON(w, http.StatusOK, map[string]any{
				"state": state, "mesh_dir": raw.MeshDir, "nodes": []any{}, "invitations": []any{},
				"error": "核心未运行：Mesh 需要 TUN 模式且核心已启动（本地代理 SOCKS 模式不支持 Mesh）。",
			})
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		_, _ = w.Write(res.body)
	}))
	meshPost := func(path string, okMsg string) http.HandlerFunc {
		return p.guard(func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodPost {
				http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
				return
			}
			b, err := io.ReadAll(io.LimitReader(r.Body, 1<<20+1))
			if err != nil {
				writeJSON(w, http.StatusBadRequest, actionResult{OK: false, Message: "读取请求失败：" + err.Error()})
				return
			}
			if len(b) > 1<<20 {
				writeJSON(w, http.StatusRequestEntityTooLarge, actionResult{OK: false, Message: "请求超过 1 MB 上限。"})
				return
			}
			if len(strings.TrimSpace(string(b))) == 0 {
				b = []byte("{}")
			}
			res, cerr := p.call(http.MethodPost, path, b, "application/json", 30*time.Second)
			if cerr != nil {
				writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "无法连接核心（Mesh 需要 TUN 模式且核心已启动）：" + cerr.Error()})
				return
			}
			if res.code != http.StatusOK {
				writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "Mesh 操作失败：" + friendlyErr(ctlErr(res))})
				return
			}
			if strings.TrimSpace(okMsg) != "" {
				var m map[string]any
				if json.Unmarshal(res.body, &m) == nil && m != nil {
					m["ok"] = true
					m["message"] = okMsg
					writeJSON(w, http.StatusOK, m)
					return
				}
				writeJSON(w, http.StatusOK, actionResult{OK: true, Message: okMsg})
				return
			}
			writeJSON(w, http.StatusOK, actionResult{OK: true, Message: "已完成"})
		})
	}
	mux.HandleFunc("/api/mesh/new", meshPost("/mesh/new", "已创建 Mesh 网络"))
	mux.HandleFunc("/api/mesh/join", meshPost("/mesh/join", "已加入 Mesh 网络"))
	mux.HandleFunc("/api/mesh/leave", meshPost("/mesh/leave", "已离开 Mesh 网络"))
	mux.HandleFunc("/api/mesh/ask", meshPost("/mesh", ""))

	mux.HandleFunc("/api/quit", p.guard(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		res, err := p.call(http.MethodPost, "/quit", nil, "", 5*time.Second)
		if err != nil {
			writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "无法连接 yamabiko 控制接口：" + err.Error()})
			return
		}
		if res.code != http.StatusOK {
			writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "停止失败：" + ctlErr(res)})
			return
		}
		writeJSON(w, http.StatusOK, actionResult{OK: true, Message: "已请求停止 TsuBasa 核心。"})
	}))
	mux.HandleFunc("/api/defaults/restore", p.guard(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		p.mu.Lock()
		defer p.mu.Unlock()
		raw, online, err := p.loadRaw()
		if err != nil {
			writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "读取配置失败：" + err.Error()})
			return
		}
		if len(raw.Nodes) == 0 {
			writeJSON(w, http.StatusOK, actionResult{OK: false, Message: "还没有节点，无法同步内置远程分组。请先添加节点或更新订阅。"})
			return
		}
		n, groups, remote := applyDefaults(&raw, true)
		if _, _, serr := p.saveRaw(raw, online); serr != nil {
			writeJSON(w, http.StatusBadGateway, actionResult{OK: false, Message: "保存失败：" + friendlyErr(serr.Error())})
			return
		}
		st := p.loadState()
		st.Seeded = true
		_ = p.saveState(st)
		src := "内置"
		if remote {
			src = "远程"
		}
		msg := fmt.Sprintf("%s规则已更新：内置远程分组 %d 个（10 个可选策略组，共 %d 条规则；已保留各组现有选择与自定义策略组/规则，苹果服务默认直连，未命中走首页节点）。", src, groups, n)
		writeJSON(w, http.StatusOK, actionResult{OK: true, Message: msg})
	}))
	mux.HandleFunc("/api/names", p.guard(func(w http.ResponseWriter, r *http.Request) {
		p.proxyGET(w, "/names", 10*time.Second)
	}))
	return mux
}

func (p *panel) page(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path != "/" {
		http.NotFound(w, r)
		return
	}
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		return
	}
	b, err := assets.ReadFile("index.html")
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(b)
}

// ---------- CLI -------------------------------------------------------------

func (p *panel) runCLI(cmd string, args []string) int {
	fail := func(msg string) int {
		fmt.Fprintln(os.Stderr, msg)
		return 1
	}
	switch cmd {
	case "nodes":
		res, err := p.call(http.MethodGet, "/nodes", nil, "", 25*time.Second)
		if err != nil {
			return fail("无法连接控制接口：" + err.Error())
		}
		if res.code != http.StatusOK {
			return fail("读取节点失败：" + ctlErr(res))
		}
		var nodes []struct {
			Name string `json:"name"`
		}
		if err := json.Unmarshal(res.body, &nodes); err != nil {
			return fail("解析节点列表失败：" + err.Error())
		}
		for _, n := range nodes {
			if strings.TrimSpace(n.Name) != "" {
				fmt.Println(n.Name)
			}
		}
		return 0
	case "switch":
		if len(args) == 0 {
			return fail("缺少节点/出口名称")
		}
		r, _ := p.switchTo(args[0], "")
		fmt.Println(r.Message)
		if !r.OK {
			return 1
		}
		return 0
	case "add-node":
		if len(args) == 0 {
			return fail("缺少节点链接")
		}
		r, _ := p.addNodes([]string{strings.Join(args, "\n")})
		fmt.Println(r.Message)
		if !r.OK {
			return 1
		}
		return 0
	case "subscription":
		u := ""
		if len(args) > 0 {
			u = args[0]
		}
		r, _ := p.setSubscription(u)
		fmt.Println(r.Message)
		if !r.OK {
			return 1
		}
		return 0
	case "subscription-info":
		res, err := p.call(http.MethodGet, "/subscription", nil, "", 10*time.Second)
		if err != nil {
			return fail("无法连接控制接口：" + err.Error())
		}
		if res.code != http.StatusOK {
			return fail(ctlErr(res))
		}
		fmt.Print(string(res.body))
		return 0
	default:
		return fail("未知命令：" + cmd)
	}
}

func main() {
	listen := flag.String("listen", "127.0.0.1:9377", "address for the dashboard UI")
	control := flag.String("control", "127.0.0.1:9301", "yamabiko control plane address (the unix socket beside -config is used for full API)")
	home, _ := os.UserHomeDir()
	defCfg := os.Getenv("YAMABIKO_CONFIG")
	if defCfg == "" {
		defCfg = filepath.Join(home, "Library", "Application Support", "Yamabiko", "yamabiko.toml")
	}
	cfg := flag.String("config", defCfg, "yamabiko config file")
	cli := flag.String("cli", "", "run one command and exit: nodes | switch | add-node | subscription | subscription-info")
	showVersion := flag.Bool("version", false, "print version and exit")
	flag.Parse()

	if *showVersion {
		fmt.Printf("yamabiko-panel %s (macOS launcher companion, yamabiko 313.71)\n", panelVersion)
		return
	}
	p := newPanel(*control, *cfg)
	if *cli != "" {
		os.Exit(p.runCLI(*cli, flag.Args()))
	}
	go p.autoLoop(context.Background())
	go p.ensureDefaults()

	srv := &http.Server{
		Addr:              *listen,
		Handler:           p.routes(),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       60 * time.Second,
	}
	if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
		log.Fatalf("yamabiko-panel: %v", err)
	}
}
