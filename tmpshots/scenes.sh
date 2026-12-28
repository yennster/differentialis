python3 "$ROOT/tmpshots/make.py" $D
defaults write $ID imageDiffMode -int 4
mem() { footprint -p $PID | grep phys_footprint | tr '\n' ' '; echo; }
start "$D/photo-a.png" "$D/photo-b.png"; shot fits
ax press "Compare Anyway"; for i in $(seq 1 40); do sleep 8; /tmp/ax $PID dump | grep -q "px differ" && break; done; echo "finished after $i"; mem; shot finished 1
/tmp/ax $PID dump | grep "px differ"; ax press "Two-Up"; sleep 3; ax press "Difference"; shot back 1; mem; stop
