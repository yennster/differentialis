defaults write $ID imagePixelInspector -bool false
snap() { /tmp/mouse 1590 990 move; sleep 2; dump "$1"; screencapture -x -C -D 1 "$OUT/$1-screen.png"; }
plus() { for _ in $(seq $1); do osascript -e 'tell application "System Events" to keystroke "+" using command down'; done; }
cpu() { ps -o cputime= -p $PID; }
cp tmpshots/v.pdf /tmp/v2.pdf; start "$ROOT/tmpshots/v.pdf" /tmp/v2.pdf; snap pdffit; plus 6; snap pdfzoom; stop
sips -z 8000 12000 "$ROOT/tmpshots/n2.png" --out /tmp/big.png >/dev/null; cp /tmp/big.png /tmp/big2.png
start /tmp/big.png /tmp/big2.png; sleep 8; snap bigfit; cpu; date +%s.%N; plus 8; sleep 3; cpu; date +%s.%N; snap big8; ps -o rss= -p $PID; stop
