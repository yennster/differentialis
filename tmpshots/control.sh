#!/bin/bash
. tmpshots/common.sh
swiftc -O tmpshots/control.swift -o /tmp/control || exit 1
mkdir -p /tmp/m/{a,b}/Sources; for f in Alpha Bravo Charlie Delta Echo; do echo 1 > /tmp/m/a/Sources/$f.swift; echo 2 > /tmp/m/b/Sources/$f.swift; done
defaults write $ID folderListLayout -string tree; start /tmp/m/a /tmp/m/b
for how in flag held; do for spot in "480 338" "550 338"; do
  n="$how-${spot% *}"; /tmp/mouse 480 282; sleep 1; /tmp/control $how $spot; sleep 1.5; shot $n
  printf none | pbcopy; key 'keystroke "Copy F"'; sleep 0.6; key 'key code 36'; sleep 1; echo "$n copied $(pbpaste)"; key 'key code 53'; sleep 0.5
done; done
/tmp/rclick 480 338; sleep 1.5; printf none | pbcopy; key 'keystroke "Copy F"'; sleep 0.6; key 'key code 36'; sleep 1; echo "right-click copied $(pbpaste)"
stop; exit 0
