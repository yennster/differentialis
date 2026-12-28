start $D/release-1.0 $D/release-1.1; sleep 2; ax click MissionControl.swift; shot flat 2
mkdir "$OUT/demo"; w="$(/tmp/winid $PID | head -1 | cut -d" " -f1)"; touch /tmp/rec
(i=100; while [ -e /tmp/rec ]; do screencapture -x -o -l "$w" "$OUT/demo/$i.png"; i=$((i+1)); sleep 0.15; done) & CAP=$!
sleep 2; ax click Tree; sleep 1; ax click "Collapse All"; sleep 1; ax click "Sources/Rocket"; key 'key code 125'; key 'key code 125'; key 'key code 125'; ax click "Tests/RocketTests"; sleep 1; ax click "Expand All"
sleep 2; rm /tmp/rec; wait $CAP; ls "$OUT/demo" | wc -l
/tmp/mouse 450 873; sleep 1; key 'keystroke "swift"'; ax click "Sources/Rocket"; shot focus 1; key 'key code 124'; shot focus-right 1; key 'key code 123'; shot focus-left 1; stop
