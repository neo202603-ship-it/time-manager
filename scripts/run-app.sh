#!/usr/bin/env bash
set -euo pipefail

APP=".build/app/TimeManager.app"
EXECUTABLE_PATTERN="/TimeManager.app/Contents/MacOS/TimeManagerApp$"

bash scripts/build-app.sh

existing_pids="$(pgrep -f "$EXECUTABLE_PATTERN" || true)"
if [[ -n "$existing_pids" ]]; then
  kill -TERM $existing_pids
  for _ in {1..50}; do
    remaining_pids="$(pgrep -f "$EXECUTABLE_PATTERN" || true)"
    [[ -z "$remaining_pids" ]] && break
    sleep 0.1
  done

  remaining_pids="$(pgrep -f "$EXECUTABLE_PATTERN" || true)"
  if [[ -n "$remaining_pids" ]]; then
    kill -KILL $remaining_pids
  fi
fi

open "$APP"
