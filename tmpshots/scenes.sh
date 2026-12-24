start $D/shop
shot 01-repo
ax press Files; shot 02-files
ax click Cart.swift; shot 03-word-highlights 3
ax menu View "Mark as Reviewed"; shot 04-reviewed
ax menu View "Next Unreviewed File"; shot 05-next-unreviewed 3
ax press "Sort files"; shot 06-sort-menu
osascript -e 'tell application "System Events" to key code 53'; sleep 1
ax press "Set Checkpoint"; shot 07-checkpoint-empty 3
printf 'struct Later {}\n' > $D/shop/Sources/Later.swift; (cd $D/shop && git add Sources/Later.swift && git commit -qm "Add later" -- Sources/Later.swift)
printf 'more\n' >> $D/shop/notes.txt
shot 08-checkpoint-changes 4
ax click Later.swift; shot 09-checkpoint-file 3
ax menu File "Show File History"; shot 10-checkpoint-history 3
stop
start $D/a $D/b
shot 20-folders 2
ax press "Mark as Reviewed"; ax click config.toml; shot 21-folder-reviewed 3
stop
start $D/m/base.swift $D/m/left.swift $D/m/right.swift
shot 30-merge 3
osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set size of window 1 to {980, 640}"; shot 31-merge-narrow 2
stop
start $D/m/base.py $D/m/left.py $D/m/right.py
shot 40-py-merge 3
stop
start $D/m/b.txt $D/m/l.txt $D/m/r.txt
shot 50-latin1 3
stop
exit 0
