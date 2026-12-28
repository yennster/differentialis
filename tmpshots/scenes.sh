key 'key code 63' || true
defaults write $ID imagePixelInspector -bool false
at() { /tmp/mouse $2 $3 move; sleep 1; /tmp/mouse $(($2+1)) $3 move; sleep 1.5; dump "$1"; screencapture -x -C -D 1 "$OUT/$1-screen.png"; }
start $D/art/orbit-v1.png $D/art/orbit-v2.png
ax click "Pixel inspector"; at opened 1200 80
at twoup 698 471
at dodge 480 850
for i in $(seq 13); do ax click 'Zoom in'; done; at zoomed 640 440
key 'keystroke "0" using command down'
key 'keystroke "2" using command down'; at oneup 800 400
key 'keystroke "3" using command down'; at split 1000 380
key 'keystroke "4" using command down'; at difference 1000 420
key 'keystroke "1" using command down'; /tmp/mouse 560 420 move
screencapture -x -C -v -V 12 "$OUT/demo.mov" & REC=$!; sleep 2
swift - <<'S' || true
import CoreGraphics
import Foundation
func p(_ x: Double, _ y: Double) { CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap); usleep(22_000) }
let stops = [(560.0,420.0),(700,470),(760,520),(700,560),(560,800),(480,840),(520,600),(1180,430),(1250,500),(1130,600)]
for (a,b) in zip(stops, stops.dropFirst()) { for i in 0..<34 { let t = Double(i)/34, e = t*t*(3-2*t); p(a.0+(b.0-a.0)*e, a.1+(b.1-a.1)*e) } }
S
for i in $(seq 15); do kill -0 $REC 2>/dev/null || break; sleep 1; done; kill $REC 2>/dev/null
size 780 700; at narrow 520 380
stop
start $D/icon-a.png $D/icon-b.png; at icon-twoup 640 420; key 'keystroke "4" using command down'; at icon-outside 905 640; stop
start $D/icon-a.png $D/broken.png; at onesided 800 420; stop
look light; start $D/art/orbit-v1.png $D/art/orbit-v2.png; key 'keystroke "1" using command down'; at light 698 471; stop
