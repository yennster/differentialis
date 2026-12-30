#!/bin/bash
# run.sh <working|sorted|commit|changeset|history>
WHAT=$1; ROOT="$PWD"; OUT="$ROOT/shots"; mkdir -p "$OUT"; exec > >(tee "$OUT/log.txt") 2>&1
BUNDLE="$ROOT/build/Build/Products/Debug/Differentialis.app"; ID=app.differentialis.Differentialis
for t in ax mouse winid keys rclick scroll; do swiftc -O tmpshots/$t.swift -o /tmp/$t || exit 1; done
sudo mdutil -a -i off > /dev/null; launchctl unload -w /System/Library/LaunchAgents/com.apple.Spotlight.plist 2> /dev/null
FILES=${FILES:-50000}; FOLDERS=${FOLDERS:-10000}
python3 tmpshots/make.py /tmp/small 40 8
[ $WHAT = cross ] && FILES=2525
if [ $WHAT = history ]; then python3 tmpshots/history.py /tmp/big 3000; else python3 tmpshots/make.py /tmp/big $FILES $FOLDERS; fi
time git -C /tmp/big status --short | wc -l
key() { osascript -e "tell application \"System Events\" to $1"; }
cpu() { ps -o cputime= -p $PID | awk -F: '{print int($(NF)+60*$(NF-1))}'; }
settle() { local calm=0 t0=$SECONDS a b; while [ $calm -lt 4 ] && [ $((SECONDS-t0)) -lt ${LIMIT:-420} ]; do a=$(cpu); sleep 2; b=$(cpu); if [ $((b-a)) -lt 1 ] && ! pgrep -x git > /dev/null; then calm=$((calm+1)); else calm=0; fi; done; echo "$(date +%T) settled after $((SECONDS-t0)) s"; }
mark() { echo "$(date +%T) == $*"; python3 -c 'import time,sys;print(int(time.time()*1000),"==",*sys.argv[1:])' "$@" >> /tmp/stall.log; }
shot() { screencapture -x "$OUT/$1.png"; }
front() { osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
set position to {100, 60}
set size to {1307, 836}
end tell"; sleep 1; }
start() { open -a "$BUNDLE" "$@"; sleep 8; PID=$(pgrep -x Differentialis | head -1); }
stop() { kill -9 $PID; sleep 2; }
prof() { sample $PID ${2:-8} -file "$OUT/sample-$1.txt" > /dev/null & }
defaults write $ID SUEnableAutomaticChecks -bool false; defaults write $ID SUHasLaunchedBefore -bool true
defaults write $ID ApplePersistenceIgnoreState -bool true; defaults write $ID appearanceMode -string dark
defaults write $ID tmpSections -bool ${SECTIONS:-false}
[ $WHAT = sorted ] && defaults write $ID gitFileSort -string testsFirst
defaults write com.apple.dock autohide -bool true; killall Dock
for _ in 1 2; do start; sleep 6; stop; done
at() { /tmp/ax $PID click "$@" | tee /dev/stderr | python3 -c '
import re,sys
m=re.findall(r"\(([-\d.]+), ([-\d.]+), ([-\d.]+), ([-\d.]+)\)", sys.stdin.read())
x,y,w,h=map(float,m[-1]) if m else (0,0,0,0)
print(int(x+w/2),int(y+h/2))'; }
# Where things are, learned from a small repository with the same layout.
start /tmp/small; front; size; settle
/tmp/ax $PID dump > "$OUT/small.txt"; shot small-commits
BIG=$(at "Big commit"); sleep 3; shot small-commit; FIELD_COMMIT=$(at "Filter files")
FILES_BUTTON=$(at "Changed files"); sleep 3; shot small-files; FIELD_WORKING=$(at "Filter files")
at "Commit history" > /dev/null; sleep 2
menu() { /tmp/rclick $1; sleep 1.5; key "keystroke \"$2\""; sleep 0.8; shot menu-$3; key 'key code 36'; sleep 3; }
menu "$BIG" "Open C" changeset; shot small-changeset; FIELD_CHANGESET=$(at "Filter files")
echo "big $BIG files $FILES_BUTTON fields $FIELD_COMMIT / $FIELD_WORKING / $FIELD_CHANGESET"
stop
list() { # field x,y
  shot $WHAT-open; local x=${1% *}
  /tmp/mouse $1; sleep 2
  field() { /tmp/mouse $1; sleep 2; }
  mark type; (sleep 1; prof type) & /tmp/keys type 30001; settle; shot $WHAT-typed
  field "$1"; mark clear; prof clear; /tmp/keys clear; settle; shot $WHAT-cleared
  field "$1"; mark type-top; /tmp/keys type "er1.s"; settle; shot $WHAT-typed-top; field "$1"; mark clear-top; /tmp/keys clear; settle; shot $WHAT-cleared-top
  mark click; /tmp/mouse $x 330; settle; shot $WHAT-clicked
  mark arrows; for _ in 1 2 3 4 5; do key 'key code 125'; done; settle; shot $WHAT-arrows
  /tmp/mouse $x 450 move; mark scroll; /tmp/scroll -230; settle; shot $WHAT-scrolled; /tmp/scroll 3000; settle
  mark review; prof review 5; key 'keystroke "r" using {command down, option down}'; settle; shot $WHAT-reviewed
  mark next; key 'keystroke "]" using {command down, option down}'; settle; shot $WHAT-next
  mark refresh; key 'keystroke "r" using command down'; settle; shot $WHAT-refreshed
}
t0=$SECONDS; while [ $(sysctl -n vm.loadavg | awk '{print int($2)}') -ge 3 ] && [ $((SECONDS-t0)) -lt 300 ]; do sleep 5; done; echo "idle after $((SECONDS-t0)) s"; top -l 2 -n 6 -o cpu -s 2 | tail -7
start /tmp/big; front; size; sleep 15; settle; shot big-commits
case $WHAT in
working|sorted) mark open; prof open 10; /tmp/mouse $FILES_BUTTON; sleep 15; settle; prof opened 3; list "$FIELD_WORKING";;
commit) mark open; prof open 10; /tmp/mouse $BIG; sleep 15; settle; list "$FIELD_COMMIT";;
changeset) mark open; menu "$BIG" "Open C" big; prof open 10; sleep 15; settle; list "$FIELD_CHANGESET";;
cross)
  /tmp/mouse $FILES_BUTTON; sleep 5; settle; shot cross-open; X=${FIELD_WORKING% *}
  for round in down up; do
    /tmp/mouse $X 450 move; /tmp/scroll -3000; settle; /tmp/mouse $X 450; settle; /tmp/scroll -300; settle; shot cross-$round-1
    if [ $round = down ]; then git -C /tmp/big checkout -q -- $(cd /tmp/big; ls -d Sources/module39/*/* | head -12); else
      find /tmp/big/Sources/module39 -name '*.swift' -exec sh -c 'echo changed >> "$1"' _ {} \;; fi
    sleep 6; settle; shot cross-$round-2; git -C /tmp/big status --short | xargs -n1 dirname 2>/dev/null | sort -u | wc -l
    /tmp/rclick $X 450; sleep 2; shot cross-$round-menu; key 'key code 53'; sleep 1
    stop; start /tmp/big; front; size; sleep 5; settle; /tmp/mouse $FILES_BUTTON; sleep 5; settle; shot cross-$round-reopened
  done;;
history)
  mark click-commit; /tmp/mouse $BIG; settle; shot hist-commit
  mark end; key 'key code 119'; settle; shot hist-end
  at "Rocket.swift" > /tmp/row; cat /tmp/row; mark file-history; menu "$(cat /tmp/row)" "Show File" hist; settle; shot file-history
  mark click; /tmp/mouse $BIG; settle; mark arrows; for _ in 1 2 3 4 5; do key 'key code 125'; done; settle; shot file-history-arrows
  mark refresh; key 'keystroke "r" using command down'; settle; shot file-history-refresh;;
esac
mark done
cp /tmp/stall.log "$OUT/"
python3 - <<'P'
name=None; s=[]
def out():
    if name: print(f"{name:24} longest {max(s,default=0):>7} ms   total {sum(s):>7} ms   stalls {len(s)}")
for l in open('/tmp/stall.log'):
    if '==' in l: out(); name=l.split('== ')[1].strip(); s=[]
    else: s.append(int(l.split()[2]))
P
exit 0
# after 1
# flat 2
# final
