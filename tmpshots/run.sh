#!/bin/bash
# Temporary: photographs the binary comparison on a GitHub Mac. Never merged.
OUT="$PWD/shots"; mkdir -p "$OUT"
BUNDLE="$PWD/build/Build/Products/Debug/Differentialis.app"
swiftc -O tmpshots/ax.swift -o /tmp/ax || exit 1
D=/tmp/demo; mkdir -p $D; cd $D
python3 - <<'P'
import plistlib
B=plistlib.FMT_BINARY
base={"CFBundleName":"Shop","CFBundleShortVersionString":"1.4.0","CFBundleVersion":"212","LSMinimumSystemVersion":"14.0","NSHighResolutionCapable":True,"Limits":{"items":40,"rate":2.5},"UTTypes":["public.text","public.image"]}
new=dict(base); new.update(CFBundleShortVersionString="1.5.0",CFBundleVersion="230",NSCameraUsageDescription="Scan a barcode"); new["Limits"]={"items":60,"rate":2.5}
w=lambda n,o,s=True: open(n,"wb").write(plistlib.dumps(o,fmt=B,sort_keys=s))
w("old.plist",base); w("new.plist",new); w("again.plist",new)
w("k1.plist",{"a":1,"b":2}); w("k2.plist",{"b":2,"a":1},False)
P
cp new.plist live.plist
head -c 6720 /dev/urandom > short.bin; cp short.bin long.bin; head -c 1024 /dev/urandom >> long.bin
PID=
shot() { sleep "${2:-1.5}"; screencapture -x "$OUT/$1.png"; /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; }
ax() { echo "== $*"; /tmp/ax $PID "$@"; sleep 1; }
start() { open -a "$BUNDLE" "$@"; sleep 14; PID=$(pgrep -x Differentialis | head -1)
osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"
size 1300 760; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
set position to {8, 34}
set size to {$1, $2}
end tell"; sleep 1; }
key() { osascript -e "tell application \"System Events\" to $1"; sleep 1; }
stop() { kill -9 $PID; sleep 1; }
defaults write com.apple.universalaccess reduceTransparency -bool false; killall cfprefsd universalaccessd Dock
start $D/old.plist $D/live.plist; stop
start $D/old.plist $D/live.plist
shot 01-summary
ax press "Copy SHA-256" 1; echo "clipboard: $(pbpaste)"; shasum -a 256 $D/old.plist
ax press Contents; shot 02-contents 4
ax press "Next change"; shot 03-next
cp $D/old.plist $D/x && python3 - <<'P'
import plistlib
p=plistlib.load(open("/tmp/demo/live.plist","rb")); p["CFBundleVersion"]="999"
open("/tmp/demo/live.plist","wb").write(plistlib.dumps(p,fmt=plistlib.FMT_BINARY))
P
shot 04-live-change 6
key 'keystroke "r" using command down'; shot 05-refresh 3
size 900 600; shot 06-narrow 2
ax press Summary; shot 07-narrow-summary 2; stop
start $D/k1.plist $D/k2.plist; ax press Contents; shot 08-same-xml 4; stop
start $D/short.bin $D/long.bin; shot 09-prefix; stop
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to not dark mode'
start /bin/ls /bin/cat; shot 10-macho; stop
exit 0
