key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
defaults write app.differentialis.Differentialis autoRefreshOnFileChange -bool false
start $D/a $D/b
ax click config.toml; sleep 3; ax press "Mark as Reviewed" 2
key 'keystroke "]" using command down'; key 'key code 124 using {command down, option down}'; shot 22-shortcut 3
key 'keystroke "s" using command down'; shot 23-after-save 6; cat $D/b/config.toml
printf 'z\n' > $D/b/late.txt; key 'keystroke "r" using command down'; shot 24-refresh 4
stop
start $D/a $D/a
shot 25-same 3; printf 'z\n' > $D/a/late.txt; key 'keystroke "r" using command down'; shot 26-same-refresh 4
stop
exit 0
