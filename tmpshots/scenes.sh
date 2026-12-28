python3 "$ROOT/tmpshots/make.py" $D; ls -l $D
defaults write $ID imageDiffMode -int 4
mem() { footprint -p $PID | grep phys_footprint | tr '\n' ' '; echo; }
start "$D/photo-a.png" "$D/photo-b.png"; mem; shot fits
ax press "Compare Anyway"; for i in $(seq 1 30); do mem; sleep 1; done; shot allowed 1
/tmp/ax $PID dump | grep -i "differ\|identical"
cp $D/photo-b.png /tmp/c.png; cat /tmp/c.png > $D/photo-b.png; sleep 6; shot after-change 1; mem; stop
start "$D/scan-a.png" "$D/scan-b.png"; shot over; size 760 700; shot over-narrow; size 1307 836
look light; stop; start "$D/scan-a.png" "$D/scan-b.png"; shot over-light; look dark; stop
start "$D/huge-a.png" "$D/huge-b.png"; shot no-button; mem; stop
