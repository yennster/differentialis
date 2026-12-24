#!/bin/bash
# Temporary: photographs the image view on a GitHub Mac. Never merged.
OUT="$PWD/shots"; mkdir -p "$OUT"
BUNDLE="$PWD/build/Build/Products/Debug/Differentialis.app"
swiftc -O tmpshots/ax.swift -o /tmp/ax & 
defaults write com.apple.universalaccess reduceTransparency -bool false; killall cfprefsd universalaccessd Dock
D=/tmp/demo; mkdir -p $D
python3 - <<'P'
import zlib,struct
def png(path,w,h,f):
    raw=b''.join(b'\0'+b''.join(bytes(f(x,y)) for x in range(w)) for y in range(h))
    c=lambda t,d: struct.pack('>I',len(d))+t+d+struct.pack('>I',zlib.crc32(t+d))
    open(path,'wb').write(b'\x89PNG\r\n\x1a\n'+c(b'IHDR',struct.pack('>IIBBBBB',w,h,8,6,0,0,0))+c(b'IDAT',zlib.compress(raw))+c(b'IEND',b''))
def icon(k):
    def f(x,y):
        d=((x-15.5)**2+(y-15.5)**2)**.5
        if d>14: return (0,0,0,0)
        if d>11: return (30,30,30,160)
        return ((240,90,60,255) if (x+y)%2 else (250,220,80,255)) if x<16+k else (60,120,240,255)
    return f
png('/tmp/demo/icon-a.png',32,32,icon(0)); png('/tmp/demo/icon-b.png',32,32,icon(3))
def big(k):
    def f(x,y):
        if x%100==0 or y%100==0: return (0,0,0,255)
        if (x//4+y//4)%2: return (x*255//1600,y*255//1200,140,255)
        return (255,255,255,255) if x<800+k else (200,220,255,255)
    return f
png('/tmp/demo/big-a.png',1600,1200,big(0)); png('/tmp/demo/big-b.png',1200,900,big(20))
P
wait
PID=
shot() { sleep "${2:-1}"; screencapture -x "$OUT/$1.png"; /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; }
ax() { echo "== $*"; /tmp/ax $PID "$@"; sleep 0.6; }
key() { osascript -e "tell application \"System Events\" to $1"; sleep 0.5; }
size() { osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set size of window 1 to {$1, $2}"; }
start() { open -a "$BUNDLE" "$@"; sleep 14; PID=$(pgrep -x Differentialis | head -1)
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to set position of window 1 to {8, 34}"; size 1400 860; sleep 1; }
stop() { kill -9 $PID; sleep 1; }
bg() { stop; defaults write app.differentialis.Differentialis imageCanvasBackground "$1"; }
printf 'one\ntwo\n' > $D/a.txt; printf 'one\nthree\n' > $D/b.txt
start $D/icon-a.png $D/icon-b.png; stop
start $D/icon-a.png $D/icon-b.png; key 'keystroke "1" using command down'
key 'key code 24 using command down'; key 'key code 24 using command down'; shot 01-image-key24
key 'key code 24 using {command down, shift down}'; shot 02-image-shift
stop; start $D/a.txt $D/b.txt; shot 03-text; key 'key code 24 using command down'; key 'key code 24 using command down'; key 'key code 24 using command down'; key 'key code 24 using command down'; shot 04-text-key24
key 'key code 24 using {command down, shift down}'; key 'key code 24 using {command down, shift down}'; key 'key code 24 using {command down, shift down}'; key 'key code 24 using {command down, shift down}'; shot 05-text-shift
stop; exit 0
