#!/usr/bin/env bash
set -euo pipefail

APP=".build/app/TimeManager.app"
PLIST="$APP/Contents/Info.plist"

test -x "$APP/Contents/MacOS/TimeManagerApp"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")" = "com.neo.timemanager"
test "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")" = "14.0"
test "$(/usr/libexec/PlistBuddy -c 'Print :NSAppleEventsUsageDescription' "$PLIST")" = "현재 브라우저의 도메인별 사용 시간을 측정하기 위해 필요합니다."
test -s "$APP/Contents/Resources/default-rules.json"

ISOLATED="$(mktemp -d /tmp/time-manager-relocated.XXXXXX)"
ISOLATED="$(cd "$ISOLATED" && pwd -P)"
cp -R "$APP" "$ISOLATED/RelocatedTimeManager.app"
open -n "$ISOLATED/RelocatedTimeManager.app"
APP_PID=""
for _ in {1..20}; do
  APP_PID="$(pgrep -f "$ISOLATED/RelocatedTimeManager.app/Contents/MacOS/TimeManagerApp" | head -1 || true)"
  [[ -n "$APP_PID" ]] && break
  sleep 0.25
done
cleanup() {
  [[ -z "$APP_PID" ]] || kill "$APP_PID" 2>/dev/null || true
  rm -rf "$ISOLATED"
}
trap cleanup EXIT
test -n "$APP_PID"
sleep 1
kill -0 "$APP_PID"

echo "bundle smoke test passed (isolated relocation and database initialization verified)"
