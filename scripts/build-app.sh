#!/usr/bin/env bash
set -euo pipefail

APP=".build/app/TimeManager.app"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/time-manager-clang-module-cache}"

swift build -c release \
  --disable-sandbox \
  --cache-path /tmp/time-manager-spm-cache \
  --scratch-path .build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/TimeManagerApp "$APP/Contents/MacOS/TimeManagerApp"
cp Resources/Info.plist "$APP/Contents/Info.plist"
find Resources -maxdepth 1 -name '*.json' -exec cp {} "$APP/Contents/Resources/" \;
test -n "$(/usr/libexec/PlistBuddy -c 'Print :NSAppleEventsUsageDescription' "$APP/Contents/Info.plist")"
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.automation.apple-events' Resources/TimeManager.entitlements)" = "true"
codesign --force --deep --sign - --entitlements Resources/TimeManager.entitlements "$APP"
