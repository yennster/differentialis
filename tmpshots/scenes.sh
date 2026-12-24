key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set size of window 1 to {$1, $2}"; }
defaults write app.differentialis.Differentialis autoRefreshOnFileChange -bool false
start $D/a $D/b
size 1500 700
ax click config.toml; sleep 3; ax press "Mark as Reviewed" 2; ax press "Next change"
osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to click menu item \"Copy Change to B\" of menu 1 of menu bar item \"View\" of menu bar 1"; shot 22-copied 2
ax press "Save changes"; shot 23-after-save 5; cat $D/b/config.toml
stop
start $D/m/e1.txt $D/m/e2.txt $D/m/e3.txt
ax press Result; ax click "one"; printf '\360\237\230\200' | pbcopy; key 'keystroke "v" using command down'
ax click "Save Merged"; shot 52-save 60
stop
exit 0
