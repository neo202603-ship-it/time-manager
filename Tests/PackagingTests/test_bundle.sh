#!/usr/bin/env bash
set -euo pipefail

APP=".build/app/TimeManager.app"
PLIST="$APP/Contents/Info.plist"

test -x "$APP/Contents/MacOS/TimeManagerApp"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")" = "com.neo.timemanager"
test "$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PLIST")" = "14.0"
test "$(/usr/libexec/PlistBuddy -c 'Print :NSAppleEventsUsageDescription' "$PLIST")" = "현재 브라우저의 도메인별 사용 시간을 측정하기 위해 필요합니다."

echo "bundle smoke test passed"
