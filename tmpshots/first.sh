source tmpshots/lib.sh
k=$WHICH
if [ $k = small ]; then
 for b in $D/bad-*; do start $D/small-a.png $b; key 1 2; shot $(basename $b .png); stop; done; exit 0
fi
start $D/$k-a.png $D/$k-b.png
for i in $(seq 40); do lim 20 /tmp/ax $PID dump | grep -q " px" && break; sleep 3; done; stat
key 1 3; shot $k-twoup; stat
