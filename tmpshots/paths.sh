#!/bin/bash
. tmpshots/common.sh
swiftc -O tmpshots/clicks.swift -o /tmp/clicks || exit 1
mkdir -p /tmp/m/{a,b}/Sources; for f in Alpha Bravo Charlie Delta Echo; do echo 1 > /tmp/m/a/Sources/$f.swift; echo 2 > /tmp/m/b/Sources/$f.swift; done
defaults write $ID folderListLayout -string tree; start /tmp/m/a /tmp/m/b
field() { /tmp/mouse 440 872; sleep 1; }
s() { sleep 1.5; shot $1; }
field; /tmp/mouse 597 282; s 1-circle; key 'key code 125'; s 1-circle-down
/tmp/mouse 480 282; sleep 1; /tmp/mouse 480 226; s 2-folder; key 'key code 124'; s 2-folder-right
field; /tmp/clicks control 480 338; s 3-control; printf none | pbcopy; key 'keystroke "Copy F"'; sleep 0.6; key 'key code 36'; sleep 1; echo "control-click copied $(pbpaste)"; s 3-control-after
/tmp/clicks double 480 310; s 4-double; key 'key code 125'; s 4-double-down
/tmp/clicks drag 480 254 480 338; s 5-drag; key 'key code 126'; s 5-drag-up
/tmp/mouse 480 600; s 6-below; key 'key code 126'; s 6-below-up
stop; exit 0
