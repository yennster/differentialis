start $D/release-1.0 $D/release-1.1; sleep 2; ax click MissionControl.swift; shot flat 2
screencapture -v -V 24 -D 1 "$OUT/demo.mov" & CAP=$!
sleep 3; ax click Tree; sleep 1; ax click "Collapse All"; sleep 1; ax click "Sources/Rocket"; key 'key code 125'; key 'key code 125'; key 'key code 125'; ax click "Tests/RocketTests"; sleep 1; ax click "Expand All"
wait $CAP; ls -la "$OUT/demo.mov"
/tmp/mouse 450 873; sleep 1; key 'keystroke "swift"'; ax click "Sources/Rocket"; shot focus 1; key 'key code 124'; shot focus-right 1; key 'key code 123'; shot focus-left 1; stop
