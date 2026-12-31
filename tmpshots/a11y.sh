#!/bin/bash
. tmpshots/common.sh
mkdir -p /tmp/m/{a,b}/Sources; for f in Alpha Bravo Charlie Delta Echo; do echo 1 > /tmp/m/a/Sources/$f.swift; echo 2 > /tmp/m/b/Sources/$f.swift; done
for layout in flat tree; do L=$APP-$layout; defaults write $ID folderListLayout -string $layout; start /tmp/m/a /tmp/m/b
  /tmp/ax $PID click Bravo.swift; sleep 1
  (/tmp/ax $PID showmenu Delta.swift &); sleep 1.5; shot $L-axmenu; printf none | pbcopy; key 'keystroke "Copy F"'; sleep 0.6; key 'key code 36'; sleep 1; echo "$L ax menu copied $(pbpaste)"
  key 'key code 53'; sleep 0.5; /tmp/ax $PID click Bravo.swift; sleep 1; key 'keystroke "ech"'; sleep 1.5; shot $L-typed-select
  key 'keystroke "m"'; sleep 1.5; shot $L-typed-m
  /tmp/ax $PID dump | grep -i 'sources' | head -3; (/tmp/ax $PID showmenu "Sources, " &); sleep 2; shot $L-foldermenu; key 'key code 53'
  /tmp/mouse 480 700; sleep 1; shot $L-below
  osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'; defaults write $ID appearanceMode -string light; stop; start /tmp/m/a /tmp/m/b; /tmp/ax $PID click Bravo.swift; sleep 1; shot $L-light; defaults write $ID appearanceMode -string dark; stop
done; exit 0
