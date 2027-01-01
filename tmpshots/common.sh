ROOT="$PWD"; OUT="$ROOT/shots"; mkdir -p "$OUT"; exec > >(tee "$OUT/log.txt") 2>&1
BUNDLE="$ROOT/build/Build/Products/Debug/Differentialis.app"; ID=app.differentialis.Differentialis
for t in ax mouse winid keys rclick scroll edges; do swiftc -O tmpshots/$t.swift -o /tmp/$t || exit 1; done
sw_vers
if [ "$RETINA" = 1 ]; then clang -fobjc-arc -framework AppKit -framework CoreGraphics tmpshots/vdisplay.m -o /tmp/vdisplay; /tmp/vdisplay > /tmp/vd.txt 2>&1 & sleep 8; cat /tmp/vd.txt; fi
sudo mdutil -a -i off > /dev/null; launchctl unload -w /System/Library/LaunchAgents/com.apple.Spotlight.plist 2> /dev/null
key() { osascript -e "tell application \"System Events\" to $1"; }
cpu() { ps -o cputime= -p $PID | awk -F: '{print int($(NF)+60*$(NF-1))}'; }
settle() { local calm=0 t0=$SECONDS a b; while [ $calm -lt 3 ] && [ $((SECONDS-t0)) -lt ${LIMIT:-240} ]; do a=$(cpu); sleep 2; b=$(cpu); if [ $((b-a)) -lt 1 ] && ! pgrep -x git > /dev/null; then calm=$((calm+1)); else calm=0; fi; done; echo "$(date +%T) settled after $((SECONDS-t0)) s"; }
mark() { echo "$(date +%T) == $*"; python3 -c 'import time,sys;print(int(time.time()*1000),"==",*sys.argv[1:])' "$@" >> /tmp/stall.log; }
shot() { screencapture -x "$OUT/$1.png"; }
front() { osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
set position to {100, 60}
set size to {1307, 836}
end tell"; sleep 1; }
start() { open -a "$BUNDLE" "$@"; sleep 8; PID=$(pgrep -x Differentialis | head -1); front; size; settle; }
stop() { kill -9 $PID; sleep 2; }
prof() { sample $PID ${2:-8} -file "$OUT/sample-$1.txt" > /dev/null & }
defaults write $ID SUEnableAutomaticChecks -bool false; defaults write $ID SUHasLaunchedBefore -bool true
defaults write $ID ApplePersistenceIgnoreState -bool true; defaults write $ID appearanceMode -string dark
defaults write com.apple.dock autohide -bool true; killall Dock
for _ in 1 2; do open -a "$BUNDLE"; sleep 14; PID=$(pgrep -x Differentialis | head -1); stop; done
report() { cp /tmp/stall.log "$OUT/"; python3 - <<'P'
name=None; s=[]
def out():
    if name: print(f"{name:34} longest {max(s,default=0):>7} ms   total {sum(s):>7} ms   stalls {len(s)}")
for l in open('/tmp/stall.log'):
    if '==' in l: out(); name=l.split('== ')[1].strip(); s=[]
    else: s.append(int(l.split()[2]))
out()
P
}
