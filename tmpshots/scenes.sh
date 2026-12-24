key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set size of window 1 to {$1, $2}"; }
defaults write app.differentialis.Differentialis autoRefreshOnFileChange -bool false
start $D/a $D/b
size 1500 700
ax click config.toml; sleep 3; ax press "Mark as Reviewed" 2
key 'keystroke "]" using command down'; key 'key code 124 using {command down, option down}'; shot 22-shortcut 3
grep -q "x = 2" $OUT/22-shortcut.txt && { echo "shortcut did nothing"; ax press "Copy change to B"; shot 22-gutter 3; }
ax press "Save changes"; shot 23-after-save 6; cat $D/b/config.toml
stop
exit 0
