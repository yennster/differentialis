#!/bin/bash
# Temporary: photographs the app on a GitHub Mac. Never merged.
ROOT="$PWD"; OUT="$ROOT/shots"; mkdir -p "$OUT"; exec > >(tee "$OUT/log.txt") 2>&1
BUNDLE="$ROOT/build/Build/Products/Debug/Differentialis.app"
ID=app.differentialis.Differentialis
for t in ax mouse winid glide; do swiftc -O tmpshots/$t.swift -o /tmp/$t || exit 1; done
clang -fobjc-arc -framework AppKit -framework CoreGraphics tmpshots/vdisplay.m -o /tmp/vdisplay || exit 1
/tmp/vdisplay > /tmp/vd.txt 2>&1 & sleep 8; cat /tmp/vd.txt; system_profiler SPDisplaysDataType | tail -30

D=/tmp/differentialis-demo; cp -R "$ROOT/tmpshots/demo" $D
cd "$ROOT"

PID=
key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
ax() { echo "== $*"; /tmp/ax $PID "$@"; sleep 1; }
dump() { /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; }
front() { PID=$(pgrep -x Differentialis | head -1); osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
set position to {100, 60}
set size to {$1, $2}
end tell"; sleep 1; }
start() { open -a "$BUNDLE" "$@"; sleep 7; front; size 1307 836; sleep 1; }
stop() { kill -9 $PID; sleep 1; }
shot() { sleep "${2:-2}"; /tmp/mouse 1590 990 move; sleep 1; echo "-- $1"; /tmp/winid $PID; dump "$1"
  screencapture -x -o -D 1 "$OUT/$1-screen.png"; screencapture -x -l "$(/tmp/winid $PID | head -1 | cut -d' ' -f1)" "$OUT/$1.png"; }
look() { defaults write $ID appearanceMode -string $1; }
defaults write $ID SUEnableAutomaticChecks -bool false; defaults write $ID SUHasLaunchedBefore -bool true
defaults write $ID ApplePersistenceIgnoreState -bool true
defaults write com.apple.dock autohide -bool true; killall Dock
defaults write -g AppleShowScrollBars -string WhenScrolling
look dark
for _ in 1 2; do open -a "$BUNDLE"; sleep 14; PID=$(pgrep -x Differentialis | head -1); stop; done
source "$ROOT/tmpshots/scenes.sh"
exit 0
