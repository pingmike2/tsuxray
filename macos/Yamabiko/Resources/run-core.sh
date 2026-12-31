#!/bin/sh
# Start yamabiko in the background and report whether it stayed up.
# usage: run-core.sh <bin> <config> <log> <pidfile> [args...]
BIN="$1"; CFG="$2"; LOG="$3"; PID="$4"
shift 4

cd "$(dirname "$CFG")" 2>/dev/null || true
# No nohup: macOS nohup fails inside `do shell script` ("can't detach from
# console: Inappropriate ioctl for device"). Ignore SIGHUP in the subshell
# instead, which survives exec into the core binary.
(
  trap '' HUP
  exec "$BIN" -config "$CFG" "$@" >>"$LOG" 2>&1 </dev/null
) &
child=$!
echo "$child" > "$PID"
sleep 2
if kill -0 "$child" 2>/dev/null; then
  exit 0
fi
exit 1
