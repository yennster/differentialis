defaults write $ID imagePixelInspector -bool true
at() { /tmp/mouse $2 $3 move; sleep 1; /tmp/mouse $(($2+1)) $3 move; sleep 1.5; dump "$1"; screencapture -x -C -D 1 "$OUT/$1-screen.png"; }
plus() { for _ in $(seq $1); do osascript -e 'tell application "System Events" to keystroke "+" using command down'; sleep 0.3; done; }
start $D/art/orbit-v1.png $D/art/orbit-v2.png; at fit 698 471; ax click "Actual pixels"; at actual 698 471; stop
start "$ROOT/tmpshots/n1.png" "$ROOT/tmpshots/n1.png"; at n1fit 698 471; plus 5; at n1a 698 471; plus 12; at n1b 698 471; /tmp/mouse 698 471 650 471; at n1c 720 480
ax click Split; at n1split 698 471; ax click Difference; at n1diff 698 471; stop
start "$ROOT/tmpshots/n2.png" "$ROOT/tmpshots/n1.png"; plus 17; at n2 698 471; at n2right 1100 471; ax click One-Up; at n2one 698 471; stop
