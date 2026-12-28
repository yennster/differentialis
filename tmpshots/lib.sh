ROOT="$GITHUB_WORKSPACE"; OUT="$ROOT/shots"; mkdir -p "$OUT"
BUNDLE="$ROOT/build/Build/Products/Debug/Differentialis.app"; ID=app.differentialis.Differentialis; D=/tmp/differentialis-demo
lim() { perl -e 'alarm shift; exec @ARGV' "$@"; }
log() { echo "$(date +%T) $*" | tee -a "$OUT/log.txt"; }
PID=$(cat /tmp/app.pid 2>/dev/null)
ax() { log "ax $*"; lim 30 /tmp/ax $PID "$@" >> "$OUT/log.txt" 2>&1; sleep 1; }
shot() { sleep 2; lim 10 /tmp/mouse 1590 990 move; lim 20 /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; lim 30 screencapture -x -l "$(lim 10 /tmp/winid $PID | head -1 | cut -d' ' -f1)" "$OUT/$1.png"; log "shot $1 $?"; }
stat() { log "$(lim 20 footprint -p $PID 2>/dev/null | grep phys_footprint | tr '\n' ' ') $(vm_stat | grep -E 'free|compressor:|Swapouts' | tr -s ' \n' ' ') cpu $(ps -o %cpu=,stat= -p $PID)"; }
