#!/bin/bash
. tmpshots/common.sh
if [ "$RETINA" = 1 ]; then clang -fobjc-arc -framework AppKit -framework CoreGraphics tmpshots/vdisplay.m -o /tmp/vdisplay; /tmp/vdisplay > /tmp/vd.txt 2>&1 & sleep 8; cat /tmp/vd.txt; fi
mkdir -p /tmp/m/{a,b}/Sources/Rocket/Deep/Inner /tmp/m/{a,b}/Tests
for i in $(seq 10 45); do echo "let v = 1" > /tmp/m/a/Sources/Rocket/Engine$i.swift; echo "let v = 2" > /tmp/m/b/Sources/Rocket/Engine$i.swift; done
for f in Fuel Orbit; do echo "let v = 1" > /tmp/m/a/Sources/Rocket/Deep/Inner/$f.swift; echo "let v = 2" > /tmp/m/b/Sources/Rocket/Deep/Inner/$f.swift; done
echo gone > /tmp/m/a/Removed.txt; echo new > /tmp/m/b/Added.txt; echo a > /tmp/m/a/Tests/T.swift; echo b > /tmp/m/b/Tests/T.swift
echo y > /tmp/m/b/Unreadable.txt; echo x > /tmp/m/a/Unreadable.txt; chmod 000 /tmp/m/b/Unreadable.txt
X=373; tree() { /tmp/ax $PID dump | grep -v "Menu" > "$OUT/$1.txt"; }
for layout in flat tree; do
  L=$APP-$layout; defaults write $ID folderListLayout -string $layout
  start /tmp/m/a /tmp/m/b; shot $L-open; tree $L-open
  /tmp/mouse 480 330; sleep 2; shot $L-click
  for _ in 1 2 3; do key 'key code 125'; sleep 0.5; done; sleep 1; shot $L-down
  key 'key code 123'; sleep 1; shot $L-left; key 'key code 123'; sleep 1; shot $L-left2; key 'key code 124'; sleep 1; key 'key code 124'; sleep 1; shot $L-right
  /tmp/mouse 480 700 move; /tmp/scroll -300; sleep 1; shot $L-scrolled; /tmp/scroll -9000; sleep 1; shot $L-bottom
  key 'key code 115'; sleep 1; shot $L-home; key 'key code 119'; sleep 1; shot $L-end
  /tmp/scroll 9000; sleep 1
  echo "#### $L edges"; [ $layout = flat ] && /tmp/edges $PID Engine12.swift || /tmp/edges $PID Orbit.swift
  /tmp/rclick 480 330; sleep 1.5; shot $L-menu; key 'keystroke "Mark"'; sleep 0.6; key 'key code 36'; sleep 2; shot $L-marked
  /tmp/rclick 480 367; sleep 1.5; key 'keystroke "Copy F"'; sleep 0.6; key 'key code 36'; sleep 1; echo "$L copied $(pbpaste)"
  key 'keystroke "]" using {command down, option down}'; sleep 1.5; shot $L-next
  /tmp/mouse 440 872; sleep 1; /tmp/keys type Engine4; sleep 1.5; shot $L-typed; /tmp/keys clear; sleep 1.5; shot $L-cleared
  /tmp/mouse 480 330; sleep 1; printf 'let v = 3\n' > /tmp/m/b/Sources/Rocket/Engine9.swift; sleep 5; shot $L-refreshed; rm /tmp/m/b/Sources/Rocket/Engine9.swift; sleep 3
  stop
done
exit 0
