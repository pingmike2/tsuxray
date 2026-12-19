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
package tsuxraycore

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"

	yam "github.com/AFK-in-RL/yamabiko/mobile"
	libxray "github.com/xtls/libxray"
)

// Version is this binding's version.
func Version() string { return "0.1.0" }

// TsubasaVersion is the tunnel core's version.
func TsubasaVersion() string { return yam.Version() }

// PacketFlow is the system's adapter, as the VPN service holds it.
type PacketFlow interface {
	WritePacket(packet []byte)
}

// ---------------------------------------------------------------- tsubasa --

// SetMemoryLimit tells the Go runtime to keep within megabytes. The system
// stops a packet tunnel extension at about 50 MB.
func SetMemoryLimit(megabytes int) { yam.SetMemoryLimit(megabytes) }

// DeriveTsubasaKeys derives the keys of the passwords in config. It takes
// 64 MiB, more than the extension may use, so the application does it and
// hands the result to the extension.
func DeriveTsubasaKeys(config string) (string, error) {
	return yam.DeriveKeys(config)
}

// PrimeTsubasaKeys gives the extension the keys the application derived.
func PrimeTsubasaKeys(keys string) error { return yam.PrimeKeys(keys) }

// StartTsubasa runs the tunnel config describes over flow and returns what
// the system's adapter is to be given, as JSON:
// {"address","prefix","mtu","dns":[...],"outside":[...],"ipv6"}.
func StartTsubasa(config, stateDir string, flow PacketFlow) (string, error) {
	if flow == nil {
		return "", errors.New("no adapter was given")
	}
	return yam.StartTunnel(config, stateDir, flow)
}

// InputTsubasaPacket gives the core one packet read from the adapter.
func InputTsubasaPacket(packet []byte) { yam.InputPacket(packet) }

// StopTsubasa ends the tunnel.
func StopTsubasa() { yam.StopTunnel() }

// TsubasaRunning reports whether the tunnel is up.
func TsubasaRunning() bool { return yam.TunnelRunning() }

// TsubasaLastError says why the tunnel last ended by itself.
func TsubasaLastError() string { return yam.TunnelLastError() }

// TsubasaControl asks the tunnel's control plane without a port being open:
// GET /status, GET /logs, POST /switch?exit=NAME. The answer is a JSON object
// {"status":200,"body":"..."}.
func TsubasaControl(method, target, body string) string {
	return yam.TunnelControl(method, target, body)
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

// FreePorts asks the system for count free loopback ports, to be skipped and
// in use, so that a fresh SOCKS inbound has a port of its own.
func FreePorts(count int, exclude []int) (string, error) {
	data, err := xrayInvoke("getFreePorts", map[string]any{"count": count, "excludePorts": exclude})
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
