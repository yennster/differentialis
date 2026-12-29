source tmpshots/lib.sh
k=$WHICH; [ $k = rgba ] || { key 2 3; shot $k-oneup; exit 0; }
key 2 3; shot $k-oneup; key 3 3; shot $k-split; stat
ax press "Actual pixels"; sleep 2; shot $k-split-1to1; key 2 2; shot $k-oneup-1to1; key 1 2; shot $k-twoup-1to1; stat
key 0 2; MX=1000 MY=500; ax press "Inspect pixels"; sleep 8; shot $k-inspector; stat
key 4 40; shot $k-difference; stat
