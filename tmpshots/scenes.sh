W=$D/long; for d in $(seq 10 40); do mkdir -p $W/1/dir$d $W/2/dir$d; for f in a b c; do echo 1 > $W/1/dir$d/$f.txt; echo 2 > $W/2/dir$d/$f.txt; done; done
p=$W/2; for i in 1 2 3 4 5 6 7 8 9 10; do p=$p/lv$i; mkdir -p $p; echo n > $p/file$i.txt; done
start $W/1 $W/2; sleep 1; ax click Tree; sleep 1; ax click "Expand All"
ax click "dir12"; ax click "dir12"; shot folder 1; /tmp/mouse 500 760; sleep 1; dump x
ax click "Collapse All"; shot collapsed 1
/tmp/mouse 500 700; sleep 1; shot empty-click 1
key 'keystroke "f" using {command down, option down}'
/tmp/mouse 450 873; sleep 1; key 'keystroke "dir35"'; ax click "dir35/b.txt"; shot search-pick 1
/tmp/mouse 450 873; key 'keystroke "a" using command down'; key 'key code 51'; shot search-cleared 2
ax menu View "Next Unreviewed File"; shot next1 1; ax click "Collapse All"; ax menu View "Next Unreviewed File"; shot next2 2
ax click "Expand All"; ax click "dir10/a.txt"; ax click Flat; shot flat 2; ax click Tree; shot back 2; stop
start $W/2 $W/1; sleep 1; ax click "lv1"; ax click "lv1"; key 'keystroke "x"'; shot deeplv 1; stop
