#!/bin/bash
# Builds PhotoFun.app (release) into ./build. Requires macOS 12+ with Xcode or the
# Xcode command line tools.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product PhotoFun
BIN="$(swift build -c release --show-bin-path)/PhotoFun"

APP="build/PhotoFun.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PhotoFun"
cp scripts/Info.plist "$APP/Contents/Info.plist"
# Ad-hoc signature so the app launches on Apple silicon.
codesign --force --sign - "$APP"
echo "Built $APP"
