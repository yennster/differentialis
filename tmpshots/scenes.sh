size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set size of window 1 to {$1, $2}"; }
key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
defaults write app.differentialis.Differentialis autoRefreshOnFileChange -bool true
start $D/m/base.swift $D/m/left.swift $D/m/right.swift
for w in 980 1500 1850; do size $w 640; shot 70-conflicts-$w 2; done
size 1500 640; ax press "Resolve All"; key 'keystroke "Take L"'; key 'key code 36'; shot 71-resolved-1500 2
stop
start $D/m/e1.txt $D/m/e2.txt $D/m/e3.txt
for w in 980 1400; do size $w 640; shot 72-clean-$w 2; done
stop
printf 'one\n' > /tmp/demo/outside.txt; printf 'two\n' > $D/a/linked.txt; ln -s /tmp/demo/outside.txt $D/b/linked.txt
start $D/a $D/b
size 1500 700; ax click linked.txt; sleep 2
key 'keystroke "]" using command down'; key 'key code 124 using {command down, option down}'; key 'keystroke "s" using command down'; shot 73-link-saved 5; cat /tmp/demo/outside.txt
stop
mkdir -p $D/big1 $D/big2; head -c 9000000 /dev/urandom > $D/big1/x.bin; head -c 9000000 /dev/urandom > $D/big2/x.bin
start $D/big1 $D/big2
size 1500 700; shot 74-binary 2
stop
exit 0
