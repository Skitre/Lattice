#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-debug}"
if [[ "$CONFIG" != "debug" && "$CONFIG" != "release" ]]; then
  echo "Usage: $0 [debug|release]" >&2
  exit 1
fi

cd "$ROOT_DIR"

ICNS_PATH="$ROOT_DIR/Resources/AppIcon.icns"
if [[ ! -f "$ICNS_PATH" ]]; then
  echo "Generating AppIcon.icns..."
  swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICNS_PATH"
fi

echo "Building Lattice ($CONFIG)..."
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
EXEC_PATH="$BIN_DIR/LatticeApp"
APP_BUNDLE="$ROOT_DIR/dist/Lattice.app"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$EXEC_PATH" "$APP_BUNDLE/Contents/MacOS/Lattice"
chmod +x "$APP_BUNDLE/Contents/MacOS/Lattice"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

SIGN_ID="${LATTICE_SIGN_IDENTITY:--}"
echo "Signing Lattice.app with identity: $SIGN_ID"
codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -f "$APP_BUNDLE" >/dev/null 2>&1 || true
fi

echo "Bundled successfully at: $APP_BUNDLE"
