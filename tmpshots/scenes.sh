B=/tmp/mid
start $B/base.swift $B/left.swift $B/merge-right.swift; settle; mark enter result; /tmp/ax $PID press Result; settle; shot mid-result
click 800 420
for i in 1 2 3; do mark result typing $i; [ $i = 3 ] && { sample $PID 4 1 -file "$OUT/sample-type.txt" >/dev/null & sleep 1; }; /tmp/keys type 'abcdefghijklmno'; settle; done
key 'keystroke "z" using command down'; mark result comment; /tmp/keys type '/*'; settle; shot mid-result-comment; stop
B=/tmp/big
start $B/base.swift $B/left.swift $B/merge-right.swift; settle; mark big enter result; sample $PID 12 1 -file "$OUT/sample-enter.txt" >/dev/null & /tmp/ax $PID press Result; settle
click 800 420; mark big result typing; /tmp/keys type 'abcdefghij'; settle; mark big result comment; /tmp/keys type '/*'; settle; shot big-result-comment; stop
B=/tmp/mid
start $B/base.swift $B/left.swift; settle; mark enter edit; sample $PID 12 1 -file "$OUT/sample-edit.txt" >/dev/null & /tmp/ax $PID press Edit; settle
click 1250 420; for i in 1 2; do mark edit typing $i; /tmp/keys type 'abcdefghij'; settle; done; shot mid-edit; stop
