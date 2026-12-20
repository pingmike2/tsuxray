package tsuxray

import (
	"io"
	"log"
	"os"
	"sync"
)

// The core's log lines are kept in memory by the yamabiko mobile package
// (TsuxrayTsubasaLogs reads them) and lost when the process goes. Tee them
// into a file so a run that ends badly still leaves its last words.
//
// SetLogFile is called once per run, before the tunnel is started.
var (
	logFileMu sync.Mutex
	logFile   *os.File
	// logBase is the original writer (the mobile package's in-memory sink),
	// captured before the first tee wraps it.
	logBase io.Writer
)

// SetLogFile sends the core's log lines to path as well as to memory.
func SetLogFile(path string) error {
	logFileMu.Lock()
	defer logFileMu.Unlock()
	if logBase == nil {
		logBase = log.Writer()
	}
	if logFile != nil {
		_ = logFile.Close()
		logFile = nil
	}
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o644)
	if err != nil {
		return err
	}
	logFile = f
	log.SetOutput(io.MultiWriter(logBase, f))
	return nil
}
