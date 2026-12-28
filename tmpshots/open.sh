source tmpshots/lib.sh
open -a "$BUNDLE" "$D/$A" "$D/$B"; sleep 7; PID=$(pgrep -x Differentialis | head -1); echo $PID > /tmp/app.pid; log "pid $PID"
lim 20 osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID)
set frontmost to true
set position of window 1 to {100, 60}
set size of window 1 to {1307, 836}
end tell"
stat; shot opened; stat
