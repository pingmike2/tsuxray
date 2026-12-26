// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

package yamabiko

import (
	"bytes"
	"io"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/AFK-in-RL/tsubasa/news"
)

// logLine is one line yamabiko logged, numbered from 1 in the order written.
type logLine struct {
	N    uint64 `json:"n"`
	Text string `json:"text"`
}

// logRing keeps the last lines written to the log so the panel can show them
// (GET /logs). It is an io.Writer for the log package, beside stderr.
type logRing struct {
	mu    sync.Mutex
	max   int
	lines []logLine // oldest first
	last  uint64    // number of the newest line; 0 before any
	part  []byte    // a line not ended yet
	news  news.News // a line was added
}

// maxLogLine bounds one kept line; a longer one is cut.
const maxLogLine = 4096

func newLogRing(max int) *logRing { return &logRing{max: max} }

func (r *logRing) Write(p []byte) (int, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	rest := p
	for {
		i := bytes.IndexByte(rest, '\n')
		if i < 0 {
			break
		}
		r.add(append(r.part, rest[:i]...))
		r.part = r.part[:0]
		rest = rest[i+1:]
	}
	if room := maxLogLine - len(r.part); room > 0 {
		if len(rest) > room {
			rest = rest[:room]
		}
		r.part = append(r.part, rest...)
	}
	return len(p), nil
}

func (r *logRing) add(line []byte) {
	line = bytes.TrimRight(line, "\r")
	if len(line) > maxLogLine {
		line = line[:maxLogLine]
	}
	r.last++
	r.lines = append(r.lines, logLine{N: r.last, Text: string(line)})
	r.news.Tell()
	if over := len(r.lines) - r.max; over > 0 {
		r.lines = append(r.lines[:0], r.lines[over:]...)
	}
}

// After returns the kept lines numbered above n, and the number of the newest
// line there is. A caller that passes back what it was last given reads on
// from there. An n beyond the newest line is from another run of yamabiko,
// whose numbers mean nothing here: it gets everything.
func (r *logRing) After(n uint64) (lines []logLine, last uint64) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if n > r.last {
		n = 0
	}
	lines = []logLine{}
	for _, l := range r.lines {
		if l.N > n {
			lines = append(lines, l)
		}
	}
	return lines, r.last
}

// coreLog is what main points the log package at; the control plane serves it.
var coreLog = newLogRing(1000)

// logsHandler serves GET /logs?after=N: {"last": M, "lines": [{"n", "text"}]}.
// Asked with wait= as well, it answers once there are lines after N.
func logsHandler(ring *logRing, writeJSON func(http.ResponseWriter, any)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !requireGET(w, r) {
			return
		}
		var after uint64
		if v := r.URL.Query().Get("after"); v != "" {
			n, err := strconv.ParseUint(v, 10, 64)
			if err != nil {
				http.Error(w, "after must be a line number", http.StatusBadRequest)
				return
			}
			after = n
		}
		next := ring.news.Next()
		lines, last := ring.After(after)
		if last == after && r.URL.Query().Has("wait") {
			_ = http.NewResponseController(w).SetWriteDeadline(time.Time{}) // it may be long
			select {
			case <-r.Context().Done():
				return
			case <-next:
			}
			lines, last = ring.After(after)
		}
		writeJSON(w, map[string]any{"last": last, "lines": lines})
	}
}

// logOutput is where the log goes: the ring GET /logs serves, the file if
// there is one (nil: none), then stderr. That comes last: a yamabiko started
// without a console (the panel starts one detached) has none, and a write
// there fails, which stops the rest of a MultiWriter.
func logOutput(file *logFile, stderr io.Writer) io.Writer {
	if file == nil {
		return io.MultiWriter(coreLog, stderr)
	}
	return io.MultiWriter(coreLog, file, stderr)
}
