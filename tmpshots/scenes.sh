source tmpshots/lib.sh
k=$WHICH
if [ $k = small ]; then
 for b in $D/bad-*; do start $D/small-a.png $b; key 1 2; shot $(basename $b .png); stop; done; exit 0
fi
start $D/$k-a.png $D/$k-b.png
for i in $(seq 40); do lim 20 /tmp/ax $PID dump | grep -q " px" && break; sleep 3; done; stat
key 1 3; shot $k-twoup; stat; key 2 3; shot $k-oneup; key 3 3; shot $k-split; stat
ax press "Actual pixels"; sleep 2; shot $k-split-1to1; key 2 2; shot $k-oneup-1to1; key 1 2; shot $k-twoup-1to1; stat
key 0 2; MX=1000 MY=500; ax press "Inspect pixels"; sleep 8; shot $k-inspector; stat
