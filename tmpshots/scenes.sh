python3 "$ROOT/tmpshots/make.py" $D
defaults write $ID imageDiffMode -int 4
lim() { perl -e 'alarm shift; exec @ARGV' "$@"; }
mem() { date +%T; lim 20 footprint -p $PID | grep phys_footprint | tr '\n' ' '; echo; }
waitdone() { local end=$((SECONDS+$1)); while [ $SECONDS -lt $end ]; do lim 10 /tmp/ax $PID dump | grep "px differ\|identical" && break; sleep 2; done; mem; }
start "$D/wide.png" "$D/tall.png"; waitdone 60; shot strips 1
for i in 1 2 3 4 5 6 7; do ax press "Zoom in"; done; shot strips-zoomed
ax press "One-Up"; shot strips-zoomed-a; mem; stop
start "$D/small-a.png" "$D/small-b.png"; shot asks; ax press "Compare Anyway"; waitdone 240; shot halved 1
for i in 1 2 3; do ax press "Zoom in"; done; shot halved-zoomed; ax press "One-Up"; ax press "B"; shot oneup-zoomed; mem; stop
