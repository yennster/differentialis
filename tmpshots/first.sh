source tmpshots/lib.sh
k=$WHICH
[ $k = small ] && exit 0
start $D/$k-a.png $D/$k-b.png
for i in $(seq 40); do lim 20 /tmp/ax $PID dump | grep -q " px" && break; sleep 3; done; stat
key 1 3; shot $k-twoup; stat
