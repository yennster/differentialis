#!/bin/bash
# Temporary: photographs the app on a GitHub Mac. Never merged.
ROOT="$PWD"; OUT="$ROOT/shots/$2"; mkdir -p "$OUT"; exec > >(tee "$OUT/log.txt") 2>&1
BUNDLE="$1"
ID=app.differentialis.Differentialis
for t in ax mouse winid; do swiftc -O tmpshots/$t.swift -o /tmp/$t || exit 1; done
clang -fobjc-arc -framework AppKit -framework CoreGraphics tmpshots/vdisplay.m -o /tmp/vdisplay || exit 1
pgrep vdisplay >/dev/null || { /tmp/vdisplay > /tmp/vd.txt 2>&1 & sleep 8; }; cat /tmp/vd.txt; system_profiler SPDisplaysDataType | tail -30

D=/tmp/differentialis-demo; rm -rf $D; cp -R "$ROOT/tmpshots/demo" $D
# The demo repository: seven commits, then uncommitted work.
R=$D/rocket-launcher; cp -R $D/release-1.0 $R; cd $R; git init -q -b main; git config user.name "Sam Rivera"; git config user.email sam@example.com
commit() { git add -A; GIT_AUTHOR_DATE="$1" GIT_COMMITTER_DATE="$1" git commit -qm "$2"; }
S=Sources/Rocket
mv Tests /tmp/hold-tests; commit "$(date -v-22d +%Y-%m-%dT10:12:00)" "Initial commit: Rocket and MissionControl"
mv /tmp/hold-tests Tests; commit "$(date -v-20d +%Y-%m-%dT15:40:00)" "Add launch tests"; git tag v1.0
cp $D/release-1.1/$S/Telemetry.swift $S/; commit "$(date -v-17d +%Y-%m-%dT09:05:00)" "Stream telemetry during ascent"
cp $D/release-1.1/README.md .; commit "$(date -v-14d +%Y-%m-%dT11:31:00)" "Document countdown holds in the README"
git rm -q $S/LegacyBeacon.swift; commit "$(date -v-9d +%Y-%m-%dT16:20:00)" "Remove the legacy beacon"
cp $D/release-1.1/CHANGELOG.md .; commit "$(date -v-6d +%Y-%m-%dT14:02:00)" "Start a changelog"
cp $D/release-1.1/$S/{MissionControl,Rocket}.swift $S/; cp $D/release-1.1/Tests/RocketTests/RocketTests.swift Tests/RocketTests/; commit "$(date -v-2d +%Y-%m-%dT13:22:00)" "Support multi-stage rockets and countdown holds"
git tag v1.1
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
look dark
for _ in 1 2; do open -a "$BUNDLE"; sleep 14; PID=$(pgrep -x Differentialis | head -1); stop; done

split() { defaults write $ID diffSplitFraction -float $1; }
V1=$D/launch-v1/MissionControl.swift; V2=$D/launch-v2/MissionControl.swift
python3 - <<'P'
import re
a=[f"let value{i} = {i} * 2" for i in range(1,12401)]; b=list(a)
for i in (1204,1207,10450,12380): b[i]+=" + 1"
del b[1210]
open('/tmp/differentialis-demo/longA.swift','w').write("\n".join(a)+"\n"); open('/tmp/differentialis-demo/longB.swift','w').write("\n".join(b)+"\n")
P
cp $V2 $D/rocket-launcher/Sources/Rocket/MissionControl.swift; echo "// one more line" >> $D/rocket-launcher/Sources/Rocket/MissionControl.swift
sed -i '' 's/Crew strapped in/Crew aboard/' $D/rocket-launcher/Sources/Rocket/MissionControl.swift
split 0.5
start $V1 $V2; shot two-arrows 3
# Drag the divider, then press an arrow
ax press "Copy this change to B"; shot after-copy 3; stop
start $D/longA.swift $D/longB.swift; shot long-4digit 3
key 'keystroke "[" using command down'; shot long-5digit 3; stop
split 0.7; start $V1 $V2; size 760 700; shot narrow-07 3; stop
split 0.8; start $V1 $V2; size 760 700; shot narrow-08 3; stop
split 0.5; start $V1 $V2
W=$(/tmp/winid $PID | head -1); echo "win $W"; ax dump > /dev/null
osascript -e 'delay 1'
/tmp/ax $PID dump | grep -i "Drag to resize"
B=$(/tmp/ax $PID dump | grep -m1 "Copy this change to B" | sed 's/.*(\([0-9.]*\), \([0-9.]*\), \([0-9.]*\), .*/\1 \2/'); echo "arrow at $B"
set -- $B; X=$(echo "$1 - 6" | bc); Y=$(echo "$2 + 60" | bc); /tmp/mouse $X $Y $(echo "$X + 150" | bc) $Y; shot dragged 3; stop
split 0.5
defaults write $ID codeFontSize -float 20; start $V1 $V2; shot font-20 3; stop
defaults write $ID codeFontSize -float 9; start $V1 $V2; shot font-9 3; stop
defaults delete $ID codeFontSize
start $D/rocket-launcher; sleep 2; ax click "MissionControl.swift"; shot one-arrow-repo 3; stop
look light; start $V1 $V2; shot light 3; stop
exit 0
