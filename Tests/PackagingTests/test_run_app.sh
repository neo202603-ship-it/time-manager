#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEST_TMP="$(mktemp -d)"
trap 'rm -rf "$TEST_TMP"' EXIT

make_fake_commands() {
  local scenario="$1"
  local bin="$TEST_TMP/$scenario/bin"
  mkdir -p "$bin"

  cat > "$bin/bash" <<'EOF'
#!/bin/bash
exit 0
EOF
  cat > "$bin/sleep" <<'EOF'
#!/bin/bash
exit 0
EOF
  cat > "$bin/open" <<'EOF'
#!/bin/bash
printf 'OPEN %s\n' "$*" >> "$CALL_LOG"
EOF
  cat > "$bin/kill" <<'EOF'
#!/bin/bash
printf 'KILL %s\n' "$*" >> "$CALL_LOG"
if [[ "${TERM_DISAPPEARS:-0}" == "1" && "$1" == "-TERM" ]]; then
  exit 1
fi
EOF
  cat > "$bin/pgrep" <<'EOF'
#!/bin/bash
count=0
[[ -f "$PGREP_COUNT" ]] && count="$(cat "$PGREP_COUNT")"
count=$((count + 1))
printf '%s' "$count" > "$PGREP_COUNT"
if [[ "$PGREP_SCENARIO" == "disappears" && "$count" -eq 1 ]]; then
  printf '101\n'
elif [[ "$PGREP_SCENARIO" == "survivor" && "$count" -eq 1 ]]; then
  printf '101\n202\n'
elif [[ "$PGREP_SCENARIO" == "survivor" ]]; then
  printf '202\n'
fi
EOF
  chmod +x "$bin"/*
}

run_scenario() {
  local scenario="$1"
  make_fake_commands "$scenario"
  export CALL_LOG="$TEST_TMP/$scenario/calls.log"
  export PGREP_COUNT="$TEST_TMP/$scenario/pgrep-count"
  export PGREP_SCENARIO="$scenario"
  export PATH="$TEST_TMP/$scenario/bin:/usr/bin:/bin"
  export TIME_MANAGER_KILL_COMMAND="$TEST_TMP/$scenario/bin/kill"
  : > "$CALL_LOG"
  (cd "$ROOT" && /bin/bash scripts/run-app.sh)
}

export TERM_DISAPPEARS=1
run_scenario disappears
grep -q '^KILL -TERM 101$' "$CALL_LOG" || { cat "$CALL_LOG"; false; }
grep -q '^OPEN .build/app/TimeManager.app$' "$CALL_LOG"
! grep -q '^KILL -KILL' "$CALL_LOG"

export TERM_DISAPPEARS=0
run_scenario survivor
grep -q '^KILL -TERM 101 202$' "$CALL_LOG" || { cat "$CALL_LOG"; false; }
grep -q '^KILL -KILL 202$' "$CALL_LOG"
grep -q '^OPEN .build/app/TimeManager.app$' "$CALL_LOG"
! grep -q '^KILL -KILL .*101' "$CALL_LOG"

echo "run-app race regression passed"
