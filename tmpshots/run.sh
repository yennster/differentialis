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
mkdir -p $D/fa $D/fb $D/repo
python3 - <<'P'
import plistlib
base={f"Key{i:03}":f"value {i}" for i in range(120)}
def w(n,c,**k):
    d=dict(base); d.update({f"Key{i:03}":f"changed {i}" for i in c}); d.update(k)
    open("/tmp/demo/"+n,"wb").write(plistlib.dumps(d,fmt=plistlib.FMT_BINARY))
w("fa/prefs.plist",[]); w("fb/prefs.plist",[5,30,60,90,110]); w("next.plist",[5,30,60,90,110],Key060="again")
w("repo/prefs.plist",[]); w("repo-new.plist",[5,60])
open("/tmp/demo/bad1.plist","wb").write(b"bplist00"+bytes(60)); open("/tmp/demo/bad2.plist","wb").write(b"bplist00"+bytes(61))
P
(cd $D/repo; git init -q -b main; git config user.name Demo; git config user.email demo@example.com; git add .; git commit -qm one; cp $D/repo-new.plist prefs.plist)
start $D/fa $D/fb; stop
start $D/fa/prefs.plist $D/fb/prefs.plist
ax press Contents; sleep 2; ax press "Next change"; ax press "Next change"; ax press "Next change"; shot 20-before 2
cp $D/next.plist $D/fb/prefs.plist; shot 21-after 5
defaults write app.differentialis.Differentialis autoRefreshOnFileChange -bool false; stop
start $D/fa $D/fb; ax click prefs.plist; sleep 3; ax press Contents; shot 22-folder 3
cp $D/repo-new.plist $D/fb/prefs.plist; key 'keystroke "r" using command down'; shot 23-folder-refreshed 4; stop
start $D/repo; ax press "Changed Files"; ax press "Changes"; ax click prefs.plist; sleep 3; ax press Contents; shot 24-repo 3; stop
start $D/bad1.plist $D/bad2.plist; ax press Contents; shot 25-damaged 3; stop
exit 0
