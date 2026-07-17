#!/usr/bin/env bash
set -euo pipefail

APP=".build/app/TimeManager.app"
EXECUTABLE_PATTERN="/TimeManager.app/Contents/MacOS/TimeManagerApp$"
KILL_COMMAND="${TIME_MANAGER_KILL_COMMAND:-kill}"

bash scripts/build-app.sh

existing_pids="$(pgrep -f "$EXECUTABLE_PATTERN" || true)"
if [[ -n "$existing_pids" ]]; then
  "$KILL_COMMAND" -TERM $existing_pids || true
  for _ in {1..50}; do
    remaining_pids="$(pgrep -f "$EXECUTABLE_PATTERN" || true)"
    [[ -z "$remaining_pids" ]] && break
    sleep 0.1
  done

  remaining_pids="$(pgrep -f "$EXECUTABLE_PATTERN" || true)"
  if [[ -n "$remaining_pids" ]]; then
    "$KILL_COMMAND" -KILL $remaining_pids || true
  fi
fi

open "$APP"
