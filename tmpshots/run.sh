#!/bin/bash
# Temporary: photographs the file mode banner on a GitHub Mac. Never merged.
OUT="$PWD/shots"; mkdir -p "$OUT"
BUNDLE="$PWD/build/Build/Products/Debug/Differentialis.app"
swiftc -O tmpshots/ax.swift -o /tmp/ax || exit 1
defaults write com.apple.universalaccess reduceTransparency -bool false; killall cfprefsd universalaccessd Dock
D=/tmp/demo/tools; mkdir -p $D; cd $D
git init -q -b main; git config user.name Demo; git config user.email demo@example.com
printf '#!/bin/sh\necho deploy\n' > deploy.sh
printf '#!/bin/sh\necho one\necho two\n' > edited.sh
cp /System/Library/CoreServices/DefaultDesktop.heic pic.heic 2>/dev/null; screencapture -x logo.png
head -c 3000 /bin/ls > tool.bin; printf 'x\n' > plain.txt
git add .; git commit -qm "Add tools"
chmod +x deploy.sh edited.sh logo.png tool.bin; printf '#!/bin/sh\necho one\necho 2\n' > edited.sh
PID=
shot() { sleep "${2:-2}"; screencapture -x "$OUT/$1.png"; /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; }
ax() { echo "== $*"; /tmp/ax $PID "$@"; sleep 1; }
menu() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to click menu item \"$2\" of menu 1 of menu bar item \"$1\" of menu bar 1"; sleep 2; }
open -a "$BUNDLE" $D; for i in $(seq 60); do sleep 2; PID=$(pgrep -x Differentialis | head -1); [ -n "$PID" ] && /tmp/ax $PID dump | grep -q "Changed files" && break; done; sleep 3; ax press Later
osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"
osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
set position to {8, 34}
set size to {1500, 800}
end tell"; sleep 2
shot 00-open
ax press "Changed files"; sleep 3; shot 01-files
for f in deploy.sh edited.sh logo.png tool.bin; do ax click $f; sleep 2; shot 1-$f
  printf none | pbcopy; menu Edit "Copy as Patch"; echo "--- patch $f"; pbpaste; echo; done
ax click deploy.sh; sleep 2
chmod -x edited.sh; sleep 6; ax click edited.sh; shot 2-edited-mode-back 3
ax click deploy.sh; printf '#!/bin/sh\necho deploy now\n' > deploy.sh; shot 3-deploy-edited 7
git checkout -q deploy.sh; chmod +x deploy.sh; shot 4-deploy-mode-only-again 7
git commit -qam "Make tools executable"; sleep 6; ax press "Commit history"; sleep 2; shot 5-commit 4
ax click deploy.sh; shot 6-commit-deploy 3
exit 0
