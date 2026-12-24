
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set size of window 1 to {$1, $2}"; }
key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
start $D/shop
ax press "Changed files"; size 1500 800; shot 02-files 3
ax click "Cart.swift"; shot 03-word-highlights 3
ax press "Set Checkpoint"; sleep 6
printf 'struct Later {}\n' > $D/shop/Sources/Later.swift; (cd $D/shop && git add Sources/Later.swift && git commit -qm "Add later" -- Sources/Later.swift)
sleep 5; ax click Later.swift; sleep 2; ax showmenu Later.swift; shot 09-checkpoint-row-menu
key 'key code 125'; key 'key code 125'; shot 10-menu-moved 1
stop
defaults write app.differentialis.Differentialis autoRefreshOnFileChange -bool false
start $D/a $D/b
ax click config.toml; sleep 2; ax menu View "Mark as Reviewed"; ax menu View "Next Change"; shot 21-before-save 1
ax menu View "Copy Change to B"; ax menu File Save; shot 22-after-save 4
stop
for w in "980 640" "1200 700" "1500 700"; do
start $D/m/base.swift $D/m/left.swift $D/m/right.swift
size $w; shot "30-merge-${w% *}" 3
stop
done
start $D/m/base.py $D/m/left.py $D/m/right.py
ax press "Resolve All"; key 'keystroke "Try"'; shot 41-resolve-menu 1; key 'key code 36'; shot 42-mergiraf 6
stop
start $D/m/e1.txt $D/m/e2.txt $D/m/e3.txt
ax press Result; ax click "one"; printf '\360\237\230\200' | pbcopy; key 'keystroke "v" using command down'; shot 51-typed 1
ax press "Save Merged"; shot 52-save 3
stop
exit 0
