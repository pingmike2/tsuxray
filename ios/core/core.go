// Package tsuxraycore is the one Go runtime the TsuXray iOS tunnel extension
// links. It carries the two cores the Android client runs as separate
// processes, behind one API:
//
//   - tsubasa, through yamabiko's adapter mode (package mobile): the system's
//     adapter is handed every packet and gives back the packets for it.
//   - Xray, through libXray: Xray-core runs in this process with a SOCKS5
//     inbound on the loopback, and the extension's tun2socks (lwIP, C) carries
//     the adapter's packets to it.
//
// Two independently built Go frameworks may not be loaded into one process
// (Go #18976), so both are linked into this single framework instead.
package tsuxray

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"runtime"
	"runtime/debug"
	"strconv"
	"sync"
	"time"

	"github.com/AFK-in-RL/tsubasa/crypto"
	"github.com/AFK-in-RL/tsubasa/relay"

	yam "github.com/pingmike2/tsuxray/ios/core/yamabiko/mobile"
	ycore "github.com/pingmike2/tsuxray/ios/core/yamabiko/yamabiko"
	libxray "github.com/xtls/libxray"
)

func init() {
	// The core's own trace goes to the same file the extension writes to, so
	// a death inside RunTunnel leaves the last step it reached behind.
	ycore.Tracef = func(line string) { Trace("go " + line) }
}

// Version is this binding's version.
func Version() string { return "0.4.6" }

// TsubasaVersion is the tunnel core's version.
func TsubasaVersion() string { return yam.Version() }

// PacketFlow is the system's adapter, as the VPN service holds it.
type PacketFlow interface {
	WritePacket(packet []byte)
}

// ---------------------------------------------------------------- tsubasa --

// SetMemoryLimit tells the Go runtime to keep within megabytes. The system
// stops a packet tunnel extension at about 50 MB.
func SetMemoryLimit(megabytes int) { debug.SetGCPercent(25); yam.SetMemoryLimit(megabytes) }

// ReleaseMemory hands back to the system the pages Go has freed but is still
// holding. SetMemoryLimit only makes the collector run earlier: the runtime
// keeps the arenas it got, and a packet tunnel extension is killed by jetsam
// on the footprint, not on the heap. The extension calls it only when the
// process footprint exceeds 16 MB, never on an unconditional timer (the
// core itself also settles once after start, yamabiko settle).
func ReleaseMemory() {
	runtime.GC()
	debug.FreeOSMemory()
}

// DeriveTsubasaKeys derives the keys of the passwords in config. It takes
// 64 MiB, more than the extension may use, so the application does it and
// hands the result to the extension.
func DeriveTsubasaKeys(config string) (string, error) {
	return yam.DeriveKeys(config)
}

// PrimeTsubasaKeys gives the extension the keys the application derived.
func PrimeTsubasaKeys(keys string) error {
	err := yam.PrimeKeys(keys)
	if err != nil {
		Trace("go: PrimeKeys failed: " + err.Error())
		return err
	}
	Trace("go: PrimeKeys ok (" + strconv.Itoa(len(keys)) + " bytes)")
	return nil
}

// StartTsubasa runs the tunnel config describes over flow and returns what
// the system's adapter is to be given, as JSON:
// {"address","prefix","mtu","dns":[...],"outside":[...],"ipv6"}.
func StartTsubasa(config, stateDir string, flow PacketFlow) (out string, err error) {
	if flow == nil {
		return "", errors.New("no adapter was given")
	}
	// A panic in here would take the whole extension down without a word.
	// Catch it and hand the stack trace back as the error instead.
	defer func() {
		if r := recover(); r != nil {
			out = ""
			err = fmt.Errorf("panic: %v\n%s", r, debug.Stack())
		}
	}()
	// 313's mobile.PacketFlow also wants ChangeSettings; wrap so the
	// gomobile-facing PacketFlow above (Swift) stays unchanged.
	return yam.StartTunnel(config, stateDir, flowWithSettings{flow})
}

// flowWithSettings adds 313's ChangeSettings to a PacketFlow (see utun.go's
// flowAdapter.ChangeSettings for why ignoring it is safe here).
type flowWithSettings struct{ PacketFlow }

func (f flowWithSettings) ChangeSettings(settings string) {
	Trace("go: ChangeSettings ignored (no mesh / exit always set): " + settings)
}

// 当前活着的适配器设备：StartTsubasaFD 返回（隧道起来）后读包循环还要继续跑，
// 所以要在这里留个引用，等 StopTsubasa 时再真正关掉它。
var activeDev *utunDevice

// StartTsubasaFD runs the tsubasa tunnel over the system's adapter descriptor
// directly: Go reads and writes the utun socket itself instead of the
// extension passing every packet across the binding. See utunfd_ios.go.
func StartTsubasaFD(config, stateDir string, fd int) (out string, err error) {
	Trace("go: entered StartTsubasaFD")
	dev, err := newUtunDevice(fd)
	if err != nil {
		Trace("go: newUtunDevice failed: " + err.Error())
		return "", err
	}
	Trace("go: device ready, calling StartTunnel")
	defer func() {
		if r := recover(); r != nil {
			out = ""
			err = fmt.Errorf("panic: %v\n%s", r, debug.Stack())
		}
	}()
	// The mobile package reads packets for the core out of a channel that its
	// InputPacket fills, and writes what the core gives it through the
	// PacketFlow we pass. So: read the adapter ourselves in Go and feed
	// InputPacket, and let the flow take the core's packets straight to the
	// adapter. Both directions stay in this process; nothing crosses the
	// binding per packet.
	stop := make(chan struct{})
	go func() {
		defer close(stop)
		consecutiveErrs := 0
		for {
			pkt, rerr := dev.ReadPacket()
			// ErrNoPacket 只是「这 200ms 没包」（读是带超时的非阻塞轮询），
			// 不是错。当成致命错误 return 会让读包 goroutine 永久退出，
			// 之后 InputPacket 再也拿不到包 —— 隧道起来了但一个字节都不通。
			if errors.Is(rerr, relay.ErrNoPacket) {
				continue
			}
			if rerr != nil {
				// 睡眠/唤醒后 utun 读可能瞬时报错。以前直接 return，读包
				// goroutine 永久退出：显示连着、包进不来，非进 App 不恢复。
				// dev 没关就退避重试，连续 50 次才认死，防 fd 真失效空转。
				if dev.isClosed() {
					return
				}
				consecutiveErrs++
				if consecutiveErrs >= 50 {
					Trace("go: utun read gave up after 50 errors: " + rerr.Error())
					return
				}
				time.Sleep(200 * time.Millisecond)
				continue
			}
			consecutiveErrs = 0
			if len(pkt) == 0 {
				continue
			}
			yam.InputPacket(pkt)
		}
	}()
	// 注意：不能在这里 defer 关 dev。yam.StartTunnel 在隧道起来后立刻返回，
	// StartTsubasaFD 随之返回，defer 一执行 dev.Close() 就把 closed 置真，
	// 读包 goroutine 当场退出 —— 隧道起来了却一个包都进不来（read=0）。
	// 读循环要活到 StopTsubasa 为止，由它来收尾。
	defer func() {
		if err != nil {
			_ = dev.Close()
			<-stop
		}
	}()
	activeDev = dev
	// 启动期间每 300ms 记一条内存（Sys/HeapAlloc）与 goroutine 数，
	// 死了也能从 trace 里看出是在内存涨到哪一步时没的。
	// 数据面计数：每 2 秒一行，能分清「一个包没从适配器读到」和「读到了但写不回去」。
	go func() {
		for i := 0; i < 30; i++ {
			time.Sleep(2 * time.Second)
			r, w, re, we := dev.counters()
			if r == 0 && w == 0 && re == "" && we == "" && i%2 == 0 {
				continue
			}
			Trace(fmt.Sprintf("go: data read=%d wrote=%d readErr=%q writeErr=%q", r, w, re, we))
		}
	}()
	go func() {
		for i := 0; i < 20; i++ {
			var m runtime.MemStats
			runtime.ReadMemStats(&m)
			Trace(fmt.Sprintf("go: heap=%dMB sys=%dMB goroutines=%d",
				m.HeapAlloc/1024/1024, m.Sys/1024/1024, runtime.NumGoroutine()))
			// 启动途中也要把已经释放的页还给系统：iOS 扩展的额度只有几十 MB，
			// 光 SetMemoryLimit 不够（heap 压下去了 sys 还在）。
			if i%3 == 2 {
				debug.FreeOSMemory()
			}
			time.Sleep(300 * time.Millisecond)
		}
	}()
	settings, startErr := yam.StartTunnel(config, stateDir, flowAdapter{dev})
	// 核心启动会一次性吃掉几十 MB（gVisor netstack 之类），即使 Go 回收了
	// heap，sys 也不还。iOS 扩展只有约 50MB 额度，不还就等着被 jetsam 杀。
	// FreeOSMemory 实测把 sys 从 141MB 压回 77MB。
	debug.FreeOSMemory()
	if startErr != nil {
		Trace("go: StartTunnel returned error: " + startErr.Error())
	} else {
		Trace("go: StartTunnel came up")
	}
	return settings, startErr
}

// InputTsubasaPacket gives the core one packet read from the adapter.
func InputTsubasaPacket(packet []byte) { yam.InputPacket(packet) }

// StopTsubasa ends the tunnel.
func StopTsubasa() {
	yam.StopTunnel()
	if d := activeDev; d != nil {
		_ = d.Close()
	}
}

// TsubasaRunning reports whether the tunnel is up.
func TsubasaRunning() bool { return yam.TunnelRunning() }

// TsubasaLastError says why the tunnel last ended by itself.
func TsubasaLastError() string { return yam.TunnelLastError() }

// TsubasaControl asks the tunnel's control plane without a port being open:
// GET /status, GET /logs, POST /switch?exit=NAME. The answer is a JSON object
// {"status":200,"body":"..."}.
func TsubasaControl(method, target, body string) string {
	ans := yam.TunnelControl(method, target, body)
	b, _ := json.Marshal(map[string]any{"status": ans.Status, "body": string(ans.Body)})
	return string(b)
}

// TsubasaLogs returns what the core logged since the last call.
func TsubasaLogs() string { return yam.Logs() }

// ------------------------------------------------------------------- xray --

// xrayInvoke calls libXray and unwraps its {"success","data","error"} answer.
func xrayInvoke(method string, payload any) (json.RawMessage, error) {
	request := map[string]any{"apiVersion": 3, "method": method}
	if payload != nil {
		request["payload"] = payload
	}
	raw, err := json.Marshal(request)
	if err != nil {
		return nil, err
	}
	var answer struct {
		Success bool            `json:"success"`
		Data    json.RawMessage `json:"data"`
		Error   string          `json:"error"`
	}
	if err := json.Unmarshal([]byte(libxray.Invoke(string(raw))), &answer); err != nil {
		return nil, err
	}
	if !answer.Success {
		if answer.Error == "" {
			answer.Error = "the Xray call failed"
		}
		return nil, errors.New(answer.Error)
	}
	return answer.Data, nil
}

// StartXray runs Xray-core on the configuration text given. It returns once
// the core is running, with its inbound listening; it answers with what went
// wrong, or with nothing when the core is up.
func StartXray(xrayJSON string) string {
	if _, err := xrayInvoke("runXray", map[string]any{"xrayJson": xrayJSON}); err != nil {
		return err.Error()
	}
	return ""
}

// StopXray ends the core. It answers with what went wrong, or with nothing.
func StopXray() string {
	if _, err := xrayInvoke("stopXray", nil); err != nil && err.Error() != "Xray is not running" {
		return err.Error()
	}
	return ""
}

// XrayRunning reports whether the core is running.
func XrayRunning() bool {
	data, err := xrayInvoke("getXrayState", nil)
	if err != nil {
		return false
	}
	var state struct {
		Running bool `json:"running"`
	}
	if err := json.Unmarshal(data, &state); err != nil {
		return false
	}
	return state.Running
}

// XrayVersion is the core's version.
func XrayVersion() string {
	data, err := xrayInvoke("xrayVersion", nil)
	if err != nil {
		return ""
	}
	var version struct {
		Version string `json:"version"`
	}
	if err := json.Unmarshal(data, &version); err != nil {
		return ""
	}
	return version.Version
}

// SetAssetDir tells Xray-core where geoip.dat and geosite.dat are: the
// resources of the extension's bundle. Call it before StartXray.
func SetAssetDir(dir string) {
	if dir == "" {
		return
	}
	_ = os.Setenv("xray.location.asset", dir)
	_ = os.Setenv("XRAY_LOCATION_ASSET", dir)
}

// FreePorts asks the system for a free loopback port for the SOCKS inbound.
// gomobile only binds []byte slices, so there is no exclude list.
func FreePorts(count int) (string, error) {
	data, err := xrayInvoke("getFreePorts", map[string]any{"count": count})
	if err != nil {
		return "", err
	}
	var ports struct {
		Ports []int `json:"ports"`
	}
	if err := json.Unmarshal(data, &ports); err != nil {
		return "", err
	}
	if len(ports.Ports) == 0 {
		return "", errors.New("no free port was found")
	}
	return fmt.Sprint(ports.Ports[0]), nil
}

// ------------------------------------------------------------- probe ------

// TsubasaProbeResult is one node's probe answer.
type TsubasaProbeResult struct {
	Name  string `json:"name"`
	OK    bool   `json:"ok"`
	RTTms int64  `json:"rtt_ms"`
}

// TsubasaProbe asks each tsubasa node for its round trip (relay probe).
// The input is a JSON array of {"name","server","password","transport","obfs","sni"}
// -- only what a probe needs. It must be called from the application, not the
// extension: deriving a node's key takes 64 MiB.
func TsubasaProbe(nodesJSON string) string {
	type node struct {
		Name      string `json:"name"`
		Server    string `json:"server"`
		Password  string `json:"password"`
		Transport string `json:"transport"`
		Obfs      bool   `json:"obfs"`
		SNI       string `json:"sni"`
		Look      string `json:"look"`  // rc.3 / 300.04: "quic" (udp) 或 "tls" (tcp)
		Hello     string `json:"hello"` // 313: "browser" = 服务端已是 313
		Via       string `json:"via"`   // 中转链密码
	}
	var list []node
	if err := json.Unmarshal([]byte(nodesJSON), &list); err != nil {
		return "[]"
	}
	out := make([]TsubasaProbeResult, len(list))
	sem := make(chan struct{}, 2) // 每次派生密钥要 64 MiB，别一次开太多
	var wg sync.WaitGroup
	for i, n := range list {
		out[i] = TsubasaProbeResult{Name: n.Name}
		wg.Add(1)
		go func(i int, n node) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			// 312 起没有 TCP 通道：tcp/auto 按核心的映射走 udp，
			// faketcp/faketcp-auto 原样。Probe 本身只发 UDP 握手。
			transport := n.Transport
			if transport == "" || transport == "auto" || transport == "tcp" {
				transport = "udp"
			}
			// 313: 不再强制 ObfsPrefix="tls"（UDP 以 TLS 记录头开头是指纹）；
			// 留空由核心按线路选，和核心自己的 /nodes 探测一致。
			cfg := relay.Config{PSK: crypto.DerivePSK(n.Password), MaxWire: 1452, Obfs: n.Obfs, Transport: transport}
			if n.Look != "" {
				// 和核心自己的 /nodes 探测一样：节点只从 look 的握手开会话，混淆关掉；
				// hello=browser 时双钥匙（TwoKeys），与 nodes.go/control.go 一致。
				cfg.Look, cfg.LookName, cfg.Obfs, cfg.TwoKeys = n.Look, n.SNI, false, n.Hello == "browser"
			}
			// via（中转链）核心自己的 /nodes 探测也不测：relay.Config 没有它的位置，
			// 真正连接时它走的是另一条路（nodeBuild.Via）。这种节点测速会显示超时。
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			if rtt, err := relay.Probe(ctx, n.Server, cfg); err == nil {
				out[i].OK = true
				out[i].RTTms = rtt.Milliseconds()
			}
		}(i, n)
	}
	wg.Wait()
	raw, err := json.Marshal(out)
	if err != nil {
		return "[]"
	}
	return string(raw)
}

// XrayPing measures each node's latency with Xray's own pingBatch: configs is
// the JSON of libXray's PingBatchRequest. The answer is a JSON array of
// {"success":bool,"delay":ms,"error":""} in the order of the configs.
func XrayPing(configs string) string {
	data, err := xrayInvoke("pingBatch", json.RawMessage(configs))
	if err != nil {
		return "[]"
	}
	var answer struct {
		Results json.RawMessage `json:"results"`
	}
	if err := json.Unmarshal(data, &answer); err != nil || len(answer.Results) == 0 {
		return string(data)
	}
	return string(answer.Results)
}
