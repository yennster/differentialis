source tmpshots/lib.sh
for i in 1 2 3; do ax press "Zoom in"; stat; done; shot zoomed; stat; ax press "One-Up"; ax press "Show A or B" 2; stat; shot zoomed-oneup; stat
