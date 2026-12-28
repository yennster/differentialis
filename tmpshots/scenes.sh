defaults write $ID imagePixelInspector -bool false
snap() { /tmp/mouse 1590 990 move; sleep 2; dump "$1"; screencapture -x -C -D 1 "$OUT/$1-screen.png"; }
tap() { osascript -e "tell application \"System Events\" to repeat $2 times
keystroke \"$1\" using command down
delay 0.25
end repeat"; }
cpu() { ps -o cputime= -p $PID; }
git fetch -q --depth 1 origin main; git worktree add -q /tmp/base FETCH_HEAD
(cd /tmp/base; /tmp/xcodegen/bin/xcodegen generate -q; xcodebuild build -project Differentialis.xcodeproj -scheme Differentialis -configuration Debug -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath /tmp/bb -quiet 2>&1 | tail -3)
cp tmpshots/v.pdf /tmp/v1.png; cp tmpshots/v.pdf /tmp/v2.png; echo >> /tmp/v2.png
sips -z 4000 6000 "$ROOT/tmpshots/n2.png" --out /tmp/big.png >/dev/null; cp /tmp/big.png /tmp/big2.png
NEW="$BUNDLE"; OLD=/tmp/bb/Build/Products/Debug/Differentialis.app
for v in new old new2 old2; do case $v in new*) BUNDLE="$NEW";; *) BUNDLE="$OLD";; esac
start /tmp/v1.png /tmp/v2.png; snap pdffit-$v; tap + 6; snap pdfzoom-$v; stop
start /tmp/big.png /tmp/big2.png; sleep 6; echo "== $v"; for _ in 1 2 3; do cpu; tap + 8; tap - 8; done; cpu; ps -o rss= -p $PID; snap big-$v; stop
done
