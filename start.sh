#!/bin/bash
# Start (or verify) the Uber Miles server. Safe to run repeatedly — watchdog uses this.
cd "$(dirname "$0")"
PY=/root/.hermes/tools/python-3.14.9+20261021-linux-arm64/bin/python3
if curl -sf --max-time 3 http://127.0.0.1:8531/healthz >/dev/null 2>&1; then
  echo "already running"
  exit 0
fi
nohup "$PY" server.py >> server.log 2>&1 &
echo $! > server.pid
sleep 1.5
if curl -sf --max-time 3 http://127.0.0.1:8531/healthz >/dev/null 2>&1; then
  echo "started (pid $(cat server.pid))"
else
  echo "FAILED to start; see server.log"
  exit 1
fi
