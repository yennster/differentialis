
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set size of window 1 to {$1, $2}"; }
key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
defaults write app.differentialis.Differentialis autoRefreshOnFileChange -bool false
start $D/a $D/b
size 1500 700
ax click config.toml; sleep 3; ax press "Mark as Reviewed" 2; shot 21-selected-reviewed 2
ax press "Next change"; ax menu View "Copy Change to B"; shot 22-copied 2; ax press "Save changes"; shot 23-after-save 4
stop
start $D/m/base.py $D/m/left.py $D/m/right.py
sleep 3; ax press "Resolve All"; shot 41-resolve-menu 1; key 'keystroke "Try"'; key 'key code 36'; shot 42-mergiraf 6
stop
start $D/m/e1.txt $D/m/e2.txt $D/m/e3.txt
ax press Result; ax click "one"; printf '\360\237\230\200' | pbcopy; key 'keystroke "v" using command down'
ax click "Save Merged"; shot 52-save 6; sample $PID 1 -file $OUT/sample.txt >/dev/null 2>&1
stop
exit 0
