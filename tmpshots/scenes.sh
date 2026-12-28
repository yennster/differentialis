defaults write $ID imagePixelInspector -bool true
at() { /tmp/mouse $2 $3 move; sleep 1; /tmp/mouse $(($2+1)) $3 move; sleep 1.5; dump "$1"; screencapture -x -C -D 1 "$OUT/$1-screen.png"; }
sips -m "/System/Library/ColorSync/Profiles/Display P3.icc" $D/art/orbit-v2.png --out $D/orbit-p3.png
start $D/art/orbit-v1.png $D/orbit-p3.png; at p3 698 471; stop
R=$D/repo; mkdir -p $R; cp $D/art/orbit-v1.png $R/orbit.png; cd $R; git init -q -b main; git config user.name "Sam Rivera"; git config user.email sam@example.com; git add .; git commit -qm "Add art"; cp $D/art/orbit-v2.png orbit.png; git commit -qam "New orbit"; cd "$ROOT"
start $R; size 900 760; sleep 1; ax click "New orbit"; sleep 2; ax click orbit.png; sleep 3; at compact 1000 420
key 'keystroke "=" using {command down, shift down}'; at compact2 1040 500; stop
