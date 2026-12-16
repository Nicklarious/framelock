#!/bin/bash
# Build FrameLock.app into ./build. Does not install to ~/Applications
# and does not delete other copies.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SDK="$(xcrun --show-sdk-path)"
BUILD="$ROOT/build"
APP="$BUILD/FrameLock.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RES="$CONTENTS/Resources"
ICONSET="$BUILD/AppIcon.iconset"
SRC_ICON="$ROOT/Resources/AppIcon.png"

echo "SDK: $SDK"
rm -rf "$APP" "$ICONSET"
mkdir -p "$MACOS" "$RES" "$ICONSET"
# Keep Spotlight from offering the compile output as a second FrameLock.
touch "$BUILD/.metadata_never_index" 2>/dev/null || true

if [[ -f "$SRC_ICON" ]]; then
  for spec in "16:icon_16x16.png" "32:icon_16x16@2x.png" "32:icon_32x32.png" "64:icon_32x32@2x.png" "128:icon_128x128.png" "256:icon_128x128@2x.png" "256:icon_256x256.png" "512:icon_256x256@2x.png" "512:icon_512x512.png" "1024:icon_512x512@2x.png"; do
    size="${spec%%:*}"
    name="${spec##*:}"
    sips -z "$size" "$size" "$SRC_ICON" --out "$ICONSET/$name" >/dev/null
  done
  iconutil --convert icns --output "$RES/AppIcon.icns" "$ICONSET"
fi

echo "Compiling FrameLock…"
swiftc -parse-as-library -O -swift-version 5 \
  -target arm64-apple-macos13.0 \
  -sdk "$SDK" \
  -framework SwiftUI \
  -framework AppKit \
  -framework CoreGraphics \
  -framework ApplicationServices \
  -framework Combine \
  -framework IOKit \
  -o "$MACOS/FrameLock" \
  "$ROOT"/Sources/*.swift

cp "$ROOT/Info.plist" "$CONTENTS/Info.plist"

SIGN_IDENTITY="${FRAMELOCK_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]] && [[ -x "$ROOT/signing/ensure-identity.sh" ]]; then
  if IDENTITY_OUT="$("$ROOT/signing/ensure-identity.sh" 2>/dev/null)"; then
    if [[ -n "$IDENTITY_OUT" ]]; then
      SIGN_IDENTITY="$IDENTITY_OUT"
    fi
  fi
fi
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "Signing identity: ad-hoc + designated requirement (set FRAMELOCK_IDENTITY to a Developer ID if you have one)"
else
  echo "Signing identity: $SIGN_IDENTITY"
fi

if command -v codesign >/dev/null; then
  xattr -cr "$APP" 2>/dev/null || true
  codesign --force --deep --sign "$SIGN_IDENTITY" \
    --identifier com.framelock.app \
    --requirements '=designated => identifier "com.framelock.app"' \
    --entitlements "$ROOT/FrameLock.entitlements" \
    --timestamp=none \
    "$APP"
fi

echo
echo "Built $APP"
echo "Open with:  open \"$APP\""
echo "If Gatekeeper blocks it:  xattr -cr \"$APP\" && open \"$APP\""
