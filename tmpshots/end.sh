#!/bin/bash
# end.sh <flat|tree>
. tmpshots/common.sh
python3 - <<'P'
import os
for i in range(50000):
    f=i//5
    for s in 'ab':
        d=f'/tmp/big/{s}/Sources/module{f%40}/group{f%400}/folder{f}'
        if i%5==0: os.makedirs(d,exist_ok=True)
        open(f'{d}/FileNumber{i}.swift','w').write(f'let value = "{s}"\n')
P
defaults write $ID folderListLayout -string $1
for variant in new; do
  start /tmp/big/a /tmp/big/b
  read -r _ X Y W H _ < <(/tmp/winid $PID | head -1)
  field() { /tmp/mouse $((X+340)) $((Y+H-24)); sleep 2; }
  mark v$variant click-top; /tmp/mouse $((X+440)) $((Y+330)); settle; shot v$variant-top
  field; /tmp/keys type 49999; settle; /tmp/mouse $((X+440)) $((Y+190)); settle; shot v$variant-typed
  field; mark v$variant clear; prof v$variant-clear 12; /tmp/keys clear; settle; shot v$variant-cleared
  for n in 1 2 3; do mark v$variant click-end-$n; prof v$variant-click-$n 6; sleep 0.5; /tmp/mouse $((X+440)) $((Y+300+n*70)); settle; done; shot v$variant-clicked
  mark v$variant arrows; for _ in 1 2 3; do key 'key code 126'; sleep 0.3; done; settle; shot v$variant-arrows
  field; mark v$variant type; /tmp/keys type 49999; settle; field; mark v$variant clear-again; /tmp/keys clear; settle; shot v$variant-cleared-again
  /tmp/mouse $((X+440)) $((Y+330)); settle
  mark v$variant type-name; key 'keystroke "FileNumber4321"'; settle; shot v$variant-named
  key 'key code 115'; settle; shot v$variant-home
  mark v$variant wheel-to-end; /tmp/mouse $((X+440)) $((Y+500)) move; for _ in $(seq 60); do /tmp/scroll -60000; sleep 0.1; done; settle; shot v$variant-wheel
  key 'key code 115'; settle; mark v$variant end-key; key 'key code 119'; settle; shot v$variant-endkey
  mark v$variant menu-end; /tmp/rclick $((X+440)) $((Y+700)); sleep 2; shot v$variant-menu; printf none | pbcopy; key 'keystroke "Copy F"'; sleep 0.8; key 'key code 36'; sleep 2; echo "$1 end menu copied $(pbpaste)"
  mark v$variant done; stop
done
report; exit 0
