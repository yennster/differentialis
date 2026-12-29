source tmpshots/lib.sh
for k in $WHICH; do [ $k = huge ] && continue
 start $D/$k-a.png $D/$k-b.png; key 1 4; stat; shot $k-twoup; stat; key 2 4; shot $k-oneup; key 3 4; shot $k-split; stat
 ax press "Actual pixels"; sleep 3; shot $k-split-1to1; key 2 3; shot $k-oneup-1to1; key 1 3; shot $k-twoup-1to1; stat; key 0 2; stop
done
for b in $D/bad-*; do [ -e $b ] || continue; start $D/small-a.png $b; key 1 2; shot $(basename $b .png); stop; done; true
