defaults write $P appearanceMode light
start /tmp/demo/old.md /tmp/demo/new.md; preview
( for i in $(seq 1 60); do screencapture -x -t jpg "$OUT/f$(printf %03d $i).jpg"; done ) &
sleep 2; ax press "Next change"; ax press "Next change"; ax press Unified; sleep 1
ax click "Show Changes As"; key 'keystroke "Tracked"'; key 'key code 36'; sleep 1
ax click "Show Changes As"; key 'keystroke "Labeled"'; key 'key code 36'; sleep 1
kill $!; stop; defaults delete $P markdownPreviewStyle; defaults delete $P diffLayoutUnified
defaults write $P appearanceMode light
WAIT=25 start /tmp/demo/a/wrap.md /tmp/demo/b/wrap.md; stop
WAIT=8 start $D; sleep 3
ax click "README.md"; sleep 2; shot 01-text
preview; shot 02-split
key 'keystroke "]" using command down'; key 'keystroke "]" using command down'; shot 03-current
ax press Unified; shot 04-unified
size 900 700; shot 05-unified-narrow
ax press Split; shot 06-split-narrow; size 1400 960
ax press "Changed files"; sleep 2; ax click "README.md"; sleep 2; preview; shot 07-working-copy
stop
defaults write $P appearanceMode dark
start /tmp/demo/a/README.md /tmp/demo/b/README.md; preview; shot 10-readme-dark
ax press Unified; shot 11-readme-unified-dark; ax press Split; stop
start /tmp/demo/a/CHANGELOG.md /tmp/demo/b/CHANGELOG.md; preview; shot 12-changelog 5; stop
for f in wrap empty big; do start /tmp/demo/a/$f.md /tmp/demo/b/$f.md; preview; shot 13-$f; stop; done
defaults write $P appearanceMode light
start; ax click "Paste Text"; sleep 2
pbcopy < $D/README.md; ax press "Replace B with the clipboard"; pbcopy < $ROOT/tmpshots/old.md; ax press "Replace A with the clipboard"; shot 20-paste
ax press Preview; shot 21-paste-preview; stop
for s in tracked cards; do defaults write $P markdownPreviewStyle $s
  start /tmp/demo/old.md /tmp/demo/new.md; preview; shot 30-$s-split; ax press Unified; shot 31-$s-unified; ax press Split; stop; done
defaults delete $P markdownPreviewStyle
start /tmp/demo/old.md /tmp/demo/new.md; preview; ax click "Show Changes As"; shot 40-style-menu; key 'key code 53'
key 'keystroke "," using command down'; sleep 2; /tmp/ax $PID scroll 9; shot 41-settings; stop
start /tmp/demo/extra-a.md /tmp/demo/extra-b.md; preview; shot 50-extra; ax press Unified; shot 51-extra-unified; ax press Split; stop
