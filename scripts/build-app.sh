#!/usr/bin/env bash
set -euo pipefail

APP=".build/app/TimeManager.app"

swift build -c release \
  --disable-sandbox \
  --cache-path /tmp/time-manager-spm-cache \
  --scratch-path .build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/TimeManagerApp "$APP/Contents/MacOS/TimeManagerApp"
cp Resources/Info.plist "$APP/Contents/Info.plist"
find Resources -maxdepth 1 -name '*.json' -exec cp {} "$APP/Contents/Resources/" \;
codesign --force --deep --sign - --entitlements Resources/TimeManager.entitlements "$APP"
