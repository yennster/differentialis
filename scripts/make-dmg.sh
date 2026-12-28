#!/usr/bin/env bash
#
# Build a drag-to-Applications .dmg for Differentialis.
#
# Usage: scripts/make-dmg.sh <path-to-.app> <output.dmg> [volume-name]
#
# Prefers `create-dmg` for a nicely laid-out window with an Applications drop
# target; falls back to a plain `hdiutil` image (which still contains the
# Applications symlink, so drag-to-install always works) if create-dmg is
# unavailable or its cosmetic AppleScript step fails on a headless CI runner.

set -euo pipefail

APP="${1:?usage: make-dmg.sh <app> <output.dmg> [volume-name]}"
OUT="${2:?usage: make-dmg.sh <app> <output.dmg> [volume-name]}"
VOLNAME="${3:-Differentialis}"

if [ ! -d "$APP" ]; then
  echo "error: app bundle not found: $APP" >&2
  exit 1
fi

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"

# If the app is already signed with a real (Developer ID) identity, leave it
# alone. Otherwise ad-hoc sign so the bundle at least carries a valid signature.
sig="$(codesign -dvv "$APP" 2>&1 || true)"
if echo "$sig" | grep -q "Signature=adhoc" || echo "$sig" | grep -qi "not signed"; then
  codesign --force --deep --sign - "$APP" 2>/dev/null || true
  # Signing deep drops the drawing service's sandbox, and it doesn't run without one.
  root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
  codesign --force --sign - --entitlements "$root/Drawing/Drawing.entitlements" \
    "$APP/Contents/XPCServices/DifferentialisDrawing.xpc"
  codesign --force --sign - "$APP"
fi

app_name="$(basename "$APP")"

# Preferred path: a polished DMG with an Applications drop link.
if command -v create-dmg >/dev/null 2>&1; then
  if create-dmg \
      --volname "$VOLNAME" \
      --window-pos 200 120 \
      --window-size 540 380 \
      --icon-size 110 \
      --icon "$app_name" 150 200 \
      --hide-extension "$app_name" \
      --app-drop-link 390 200 \
      --hdiutil-retries 5 \
      "$OUT" "$APP"; then
    echo "create-dmg produced $OUT"
  else
    echo "create-dmg exited non-zero; will verify / fall back."
  fi
fi

# Fallback: plain compressed DMG that still has the Applications symlink.
if [ ! -f "$OUT" ]; then
  echo "Falling back to hdiutil…"
  staging="$(mktemp -d)"
  cp -R "$APP" "$staging/"
  ln -s /Applications "$staging/Applications"
  hdiutil create -volname "$VOLNAME" -srcfolder "$staging" -ov -format UDZO "$OUT"
  rm -rf "$staging"
fi

echo "DMG ready: $OUT"
