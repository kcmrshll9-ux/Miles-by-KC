#!/usr/bin/env bash
# Start the local phone server with the Python on PATH (or MILEAGE_PYTHON).
set -eu
cd -- "$(dirname -- "$0")"

PYTHON_BIN="${MILEAGE_PYTHON:-python3}"
PORT="${MILEAGE_PORT:-8531}"
case "$PORT" in ''|*[!0-9]*) echo "MILEAGE_PORT must be a number" >&2; exit 1;; esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "MILEAGE_PORT must be between 1 and 65535" >&2
  exit 1
fi
if ! command -v "$PYTHON_BIN" >/dev/null 2>&1; then
  echo "Python not found. Set MILEAGE_PYTHON to your Python 3 executable." >&2
  exit 1
fi

healthy() {
  "$PYTHON_BIN" - "$PORT" <<'PY'
import json, sys, urllib.request
try:
    with urllib.request.urlopen('http://127.0.0.1:%s/healthz' % sys.argv[1], timeout=2) as r:
        result = json.load(r)
    sys.exit(0 if result.get('ok') is True and result.get('app') == 'uber-miles' else 1)
except Exception:
    sys.exit(1)
PY
}

if healthy; then
  echo "Uber Miles is already running at http://localhost:$PORT"
  exit 0
fi
umask 077
nohup "$PYTHON_BIN" server.py >>server.log 2>&1 &
SERVER_PID=$!
printf '%s\n' "$SERVER_PID" >server.pid
for attempt in 1 2 3 4 5; do
  if healthy; then
    echo "Uber Miles is running at http://localhost:$PORT (pid $SERVER_PID)"
    exit 0
  fi
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then break; fi
  sleep 1
done
echo "Could not start Uber Miles. See server.log; the port may already be in use." >&2
exit 1
