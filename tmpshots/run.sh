#!/bin/bash
ROOT="$PWD"; OUT="$ROOT/shots"; mkdir -p "$OUT"; exec > >(tee "$OUT/log.txt") 2>&1
BUNDLE="$ROOT/build/Build/Products/Debug/Differentialis.app"; ID=app.differentialis.Differentialis; D=/tmp/demo
for t in ax mouse winid keys; do swiftc -O tmpshots/$t.swift -o /tmp/$t || exit 1; done
clang -fobjc-arc -framework AppKit -framework CoreGraphics tmpshots/vdisplay.m -o /tmp/vdisplay || exit 1
/tmp/vdisplay > /tmp/vd.txt 2>&1 & sleep 8; cat /tmp/vd.txt
cp -R tmpshots/demo $D
python3 - <<'P'
import os
for D,N in (('/tmp/big',60000),('/tmp/mid',5000)):
  os.makedirs(D,exist_ok=True)
  lines=[f'    let value{i} = compute(index, "two", {i}) // three\n' for i in range(N)]
  for n,c in (('base',None),('left',('// left\n',10)),('right',('// right\n',N-9)),('merge-right',('// other\n',10))):
      l=list(lines)
      if c: l[c[1]]=c[0]
      open(f'{D}/{n}.swift','w').write(''.join(l))
P
ls -l /tmp/big
key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
ax() { echo "== $*"; /tmp/ax $PID "$@"; sleep 1; }
front() { PID=$(pgrep -x Differentialis | head -1); osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
set position to {100, 60}
set size to {1307, 836}
end tell"; sleep 1; }
shot() { sleep 1; screencapture -x -o -l "$(/tmp/winid $PID | head -1 | cut -d' ' -f1)" "$OUT/$1.png"; /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; }
stop() { kill -9 $PID; sleep 1; }
start() { open -a "$BUNDLE" "$@"; sleep 7; front; size; }
cpu() { ps -o cputime= -p $PID | awk -F: '{print int($(NF)+60*$(NF-1))}'; }
settle() { local calm=0 t0=$SECONDS a b; while [ $calm -lt 2 ] && [ $((SECONDS-t0)) -lt 120 ]; do a=$(cpu); sleep 3; b=$(cpu); if [ $((b-a)) -lt 1 ]; then calm=$((calm+1)); else calm=0; fi; done; echo "settled after $((SECONDS-t0)) s"; }
mark() { python3 -c 'import time,sys;print(int(time.time()*1000),"==",*sys.argv[1:])' "$@" >> /tmp/stall.log; }
click() { /tmp/mouse "$@"; sleep 1; }
defaults write $ID SUEnableAutomaticChecks -bool false; defaults write $ID SUHasLaunchedBefore -bool true
defaults write $ID ApplePersistenceIgnoreState -bool true; defaults write $ID appearanceMode -string dark
defaults write com.apple.dock autohide -bool true; killall Dock
for _ in 1 2; do open -a "$BUNDLE"; sleep 14; PID=$(pgrep -x Differentialis | head -1); stop; done
source tmpshots/scenes.sh
echo "--- stalls"; cat /tmp/stall.log
ls ~/Library/Logs/DiagnosticReports
exit 0
