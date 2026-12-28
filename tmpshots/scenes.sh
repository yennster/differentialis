python3 "$ROOT/tmpshots/make.py" $D
defaults write $ID imageDiffMode -int 4
mem() { footprint -p $PID | grep phys_footprint | tr '\n' ' '; echo; }
waitdone() { for i in $(seq 1 130); do /tmp/ax $PID dump | grep -q "px differ\|identical" && break; sleep 8; done; echo "waited $i"; mem; }
start "$D/wide.png" "$D/tall.png"; waitdone; shot strips 1; ax press "Split"; shot strips-split; stop
start "$D/scan-a.png" "$D/scan-b.png"; shot asks; ax press "Compare Anyway"; waitdone; shot halved 1
ax press "Zoom in"; ax press "Zoom in"; ax press "Zoom in"; ax press "Zoom in"; shot halved-zoomed; ax press "One-Up"; ax press "B"; shot oneup-zoomed; stop
