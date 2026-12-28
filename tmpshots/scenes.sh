defaults write $ID imagePixelInspector -bool true
at() { /tmp/mouse $2 $3 move; sleep 1; /tmp/mouse $(($2+1)) $3 move; sleep 1.5; dump "$1"; screencapture -x -C -D 1 "$OUT/$1-screen.png"; }
start $D/art/orbit-v1.png $D/art/orbit-v2.png
/tmp/mouse 560 420 move
screencapture -x -C -v -V 14 "$OUT/demo.mov" & REC=$!; sleep 3; /tmp/glide
for i in $(seq 15); do kill -0 $REC 2>/dev/null || break; sleep 1; done
for i in $(seq 13); do ax click 'Zoom in'; done
for i in 1 2 3; do /tmp/mouse 680 400 450 400; sleep 1; done
at zoomed 640 440; stop
mkdir -p $D/old $D/new; cp $D/icon-a.png $D/new/added.png; cp $D/art/orbit-v1.png $D/old/orbit.png; cp $D/art/orbit-v2.png $D/new/orbit.png
start $D/old $D/new; size 900 760; ax click added.png; sleep 2; at onesided 900 420
ax click orbit.png; sleep 2; at narrow 800 420; stop
