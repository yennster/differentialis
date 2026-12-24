#!/bin/bash
OUT="$PWD/shots"; mkdir -p "$OUT"; ROOT="$PWD"
BUNDLE="$PWD/build/Build/Products/Debug/Differentialis.app"
swiftc -O tmpshots/ax.swift -o /tmp/ax || exit 1
defaults write com.apple.universalaccess reduceTransparency -bool false; killall cfprefsd universalaccessd; defaults write com.apple.dock autohide -bool true; killall Dock
D=/tmp/demo/docs; mkdir -p $D; cp "$ROOT"/tmpshots/old.md $D/README.md; cd $D
git init -q -b main; git config user.name Demo; git config user.email demo@example.com; git add .; git commit -qm "Describe the shop"; cp "$ROOT"/tmpshots/new.md README.md; git commit -qam "Update the plans"; printf "\nCall us on Mondays.\n" >> README.md
cp "$ROOT"/tmpshots/extra-a.md /tmp/demo/extra-a.md; cp "$ROOT"/tmpshots/extra-b.md /tmp/demo/extra-b.md
cd /tmp/demo; cp "$ROOT"/tmpshots/{old,new}.md .; mkdir a b; cp $ROOT/README.md a/README.md; sed 's/diff/DIFF/' $ROOT/README.md > b/README.md; cp $ROOT/CHANGELOG.md a/CHANGELOG.md; tail -n +12 $ROOT/CHANGELOG.md > b/CHANGELOG.md
printf 'one\ntwo\n' > a/wrap.md; printf 'one two\n' > b/wrap.md; printf '' > a/empty.md; cp a/empty.md b/empty.md
python3 -c "print('text '*150000)" > a/big.md; cp a/big.md b/big.md
PID=
shot() { sleep "${2:-1.5}"; screencapture -x "$OUT/$1.png"; /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; }
ax() { echo "== $*"; /tmp/ax $PID "$@"; sleep 1; }
key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set size of window 1 to {$1, $2}"; sleep 1; }
front() { PID=$(pgrep -x Differentialis | head -1); osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
set position to {40, 40}
set size to {${1:-1400}, ${2:-960}}
end tell"; sleep 1; }
start() { open -a "$BUNDLE" "$@"; sleep ${WAIT:-6}; front; }
stop() { kill -9 $PID; sleep 1; }
preview() { ax click "View As"; key 'keystroke "Preview"'; key 'key code 36'; sleep 3; }
P=app.differentialis.Differentialis
source "$ROOT/tmpshots/scenes.sh"
exit 0
