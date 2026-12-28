source tmpshots/lib.sh
ax press "Compare Anyway"
end=$((SECONDS+500)); while [ $SECONDS -lt $end ]; do stat; lim 15 /tmp/ax $PID dump | grep "px differ\|identical\|be computed\|compute the diff" | head -1 | tee -a "$OUT/log.txt" | grep -q . && break; sleep 3; done
lim 30 sample $PID 2 -file "$OUT/sample.txt" > /dev/null 2>&1; stat
