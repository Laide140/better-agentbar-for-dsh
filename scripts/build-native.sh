#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NATIVE="$ROOT/native"
APP="$NATIVE/AgentBar.app"

mkdir -p "$NATIVE/.cache/swiftpm" "$NATIVE/.cache/clang" "$NATIVE/.cache/home"

cd "$NATIVE"
HOME="$NATIVE/.cache/home" \
SWIFTPM_MODULECACHE_OVERRIDE="$NATIVE/.cache/clang" \
CLANG_MODULE_CACHE_PATH="$NATIVE/.cache/clang" \
swift build -c release --disable-sandbox \
  --scratch-path "$NATIVE/.build" \
  --cache-path "$NATIVE/.cache/swiftpm" \
  --config-path "$NATIVE/.cache/swiftpm" \
  --security-path "$NATIVE/.cache/swiftpm"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$NATIVE/.build/release/agentbar" "$APP/Contents/MacOS/agentbar"
chmod 755 "$APP/Contents/MacOS/agentbar"
cp "$NATIVE/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$NATIVE/Resources/AgentBar.icns" "$APP/Contents/Resources/AgentBar.icns"
codesign --force --sign - "$APP" >/dev/null

echo "Built $APP"
