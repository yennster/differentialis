for big in mid big; do B=/tmp/$big
start $B/base.swift $B/left.swift; settle; mark $big enter edit; /tmp/ax $PID press Edit; settle; shot $big-edit
click 1250 420; for i in 1 2; do mark $big edit typing $i; /tmp/keys type 'abcdefghij'; settle; done; mark $big edit comment; /tmp/keys type '/*'; settle; shot $big-edit-comment; stop
start $B/base.swift $B/left.swift $B/merge-right.swift; settle; mark $big enter result; /tmp/ax $PID press Result; settle; shot $big-result
click 800 420; for i in 1 2; do mark $big result typing $i; /tmp/keys type 'abcdefghij'; settle; done; mark $big result comment; /tmp/keys type '/*'; settle; shot $big-result-comment; stop
done
