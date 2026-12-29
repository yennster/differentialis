ROOT="$GITHUB_WORKSPACE"; OUT="$ROOT/shots"; mkdir -p "$OUT"
BUNDLE="$ROOT/build/Build/Products/Debug/Differentialis.app"; ID=app.differentialis.Differentialis; D=/tmp/differentialis-demo
lim() { perl -e 'alarm shift; exec @ARGV' "$@"; }
log() { echo "$(date +%T) $*" | tee -a "$OUT/log.txt"; }
PID=$(cat /tmp/app.pid 2>/dev/null)
ax() { log "ax $*"; lim 30 /tmp/ax $PID "$@" >> "$OUT/log.txt" 2>&1; sleep 1; }
key() { lim 20 osascript -e "tell application \"System Events\" to keystroke \"$1\" using command down"; sleep "${2:-3}"; }
shot() { sleep 2; lim 10 /tmp/mouse ${MX:-1590} ${MY:-990} move; sleep 1; lim 20 /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; lim 30 screencapture -x -l "$(lim 10 /tmp/winid $PID | head -1 | cut -d' ' -f1)" "$OUT/$1.png"; log "shot $1 $?"; }
stat() { log "$(lim 20 footprint -p $PID 2>/dev/null | grep phys_footprint | tr '\n' ' ') $(vm_stat | grep -E 'free|Swapouts' | tr -s ' \n' ' ')"; }
start() { open -a "$BUNDLE" "$@"; sleep 8; PID=$(pgrep -x Differentialis | head -1); echo $PID > /tmp/app.pid; log "pid $PID $*"
lim 20 osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID)
set frontmost to true
set position of window 1 to {100, 60}
set size of window 1 to {1307, 836}
end tell"; }
stop() { kill -9 $PID; sleep 2; }
