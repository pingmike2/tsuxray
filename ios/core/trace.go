package tsuxray

import (
	"os"
	"sync"
	"time"
)

// tracePath is the extension's trace file, set at startTunnel. Writing here
// from the Go side says how far the core got even when the process is killed
// before it returns — the Swift side writes its own lines to the same file.
var (
	traceMu   sync.Mutex
	tracePath string
)

// SetTraceFile tells the core where to write its own trace lines.
func SetTraceFile(path string) {
	traceMu.Lock()
	tracePath = path
	traceMu.Unlock()
}

// Trace appends one stamped line to the trace file (no-op while unset). It
// opens, writes and closes every time so nothing is left in a buffer when the
// process goes.
func Trace(text string) {
	traceMu.Lock()
	path := tracePath
	traceMu.Unlock()
	if path == "" {
		return
	}
	if st, err := os.Stat(path); err == nil && st.Size() > 512*1024 {
		os.Rename(path, path+".1")
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o644)
	if err != nil {
		return
	}
	_, _ = f.WriteString(time.Now().UTC().Format("15:04:05") + " " + text + "\n")
	_ = f.Close()
}
