#!/bin/bash
. tmpshots/common.sh
mkdir -p /tmp/m/{a,b}/Sources; for f in Alpha Bravo Charlie Delta Echo; do echo 1 > /tmp/m/a/Sources/$f.swift; echo 2 > /tmp/m/b/Sources/$f.swift; done
n() { echo "---- $*" | tee -a /tmp/focus.log; }
now() { sleep 1.5; shot $1; echo "$1: $(/tmp/ax $PID dump | grep -o '/private/tmp/m/b/Sources[^ ]*\|[A-Z][a-z]*\.swift' | sort | uniq -c | sort -rn | head -1)"; }
defaults write $ID folderListLayout -string flat
for v in $VARIANTS; do V=$APP-$v; defaults write $ID tmpVariant -int $v
  start /tmp/m/a /tmp/m/b
  n $V click Bravo; /tmp/ax $PID click Bravo.swift; now $V-1click
  n $V down; key 'key code 125'; now $V-2down
  n $V type ech; key 'keystroke "ech"'; now $V-3typed
  n $V click Charlie; /tmp/ax $PID click Charlie.swift; now $V-4click
  n $V field then Delta; /tmp/mouse 440 872; sleep 1; /tmp/ax $PID click Delta.swift; now $V-5click
  n $V up; key 'key code 126'; now $V-6up
  stop
done
cp /tmp/focus.log shots/; cat /tmp/focus.log; exit 0
