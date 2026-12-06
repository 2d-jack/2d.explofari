#!/bin/zsh
# Builds 2d.explofari.app with only the Xcode Command Line Tools.
#   ./build.sh            → release build in ./build/2d.explofari.app
#   ./build.sh install    → build and install to /Applications, then open it
#   ./build.sh run        → build and open from ./build
#   SIGN_ID="Developer ID Application: …" ./build.sh   → sign with your identity
set -euo pipefail
cd "${0:A:h}"
CONFIG=${CONFIG:-release}
swift build -c "$CONFIG"
BIN=$(swift build -c "$CONFIG" --show-bin-path)/Explofari
APP=build/2d.explofari.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Explofari"
cp Support/Info.plist "$APP/Contents/Info.plist"
if [[ ! -f build/AppIcon.icns || Support/make-icon.swift -nt build/AppIcon.icns ]]; then
  ICON=build/AppIcon.iconset; rm -rf "$ICON"; mkdir -p "$ICON"
  swift Support/make-icon.swift build/icon-1024.png
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out "$ICON/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon-1024.png --out "$ICON/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICON" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The Dirtyline wordmark font is NOT bundled: its licence covers desktop/web use only (apps need a
# custom licence). Install it on the Mac (Font Book / ~/Library/Fonts) and the browser picks it up.
codesign --force --deep --sign "${SIGN_ID:--}" --entitlements Support/Explofari.entitlements "$APP"
echo "Built $APP"
case "${1:-}" in
  run) open "$APP" ;;
  install)
    pkill -x Explofari 2>/dev/null || true
    rm -rf "/Applications/2d.explofari.app"
    ditto "$APP" "/Applications/2d.explofari.app"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/2d.explofari.app"
    echo "Installed /Applications/2d.explofari.app"
    open "/Applications/2d.explofari.app" ;;
esac
