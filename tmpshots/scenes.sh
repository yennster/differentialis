python3 "$ROOT/tmpshots/make.py" $D
peak() { footprint -p $PID 2>/dev/null | grep -i "phys_footprint" | tr '\n' ' '; }
measure() { # build name mode a b
  defaults write $ID imageDiffMode -int $3
  open -a "$BUNDLE" "$D/$4" "$D/$5"; sleep 3; PID=$(pgrep -x Differentialis | head -1)
  local r=ok; for i in $(seq 1 25); do
    kill -0 $PID 2>/dev/null || { r=died; break; }
    m=$(peak)
    mb=$(footprint -p $PID 2>/dev/null | grep -i "phys_footprint:" | awk '{v=$2; if($3=="GB")v*=1024; if($3=="KB")v/=1024; print int(v)}')
    [ "${mb:-0}" -gt 9000 ] && { r="stopped over 9000 MB"; break; }
    sleep 1; done
  echo "RESULT $1 mode$3 $2: $r | $m"
  if [ "$1" = new ] && [ "$r" = ok ]; then front; size 1307 836; shot "$2-mode$3" 1; fi
  kill -9 $PID 2>/dev/null; sleep 2
}
NEW=$BUNDLE; OLD="$ROOT/old/build/Build/Products/Debug/Differentialis.app"
sysctl hw.memsize; footprint -p $$ | head -5
for b in old new; do [ $b = old ] && BUNDLE=$OLD || BUNDLE=$NEW
  for m in 4 1; do
    measure $b big $m big-a.png big-b.png; measure $b pdf $m pdf-a.png pdf-b.png
    measure $b canvas $m wide.png tall.png; measure $b rot $m rot-a.png rot-b.png
    measure $b photo $m photo-a.png photo-b.png
  done; done
