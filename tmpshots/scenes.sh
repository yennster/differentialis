preview() { ax click "View As"; sleep 1; key 'keystroke "pre"'; key 'key code 36'; sleep 3; }
set_() { defaults write $ID "$1" "${@:2}"; }
M="$D/old/index.mdx $D/new/index.mdx"; N="$D/old/forecast.ipynb $D/new/forecast.ipynb"
for l in page cards icons; do
  set_ markdownPreviewLayout -string $l
  look light; set_ diffLayoutUnified -bool false; start $M; preview; size 1307 1000; shot mdx-$l; stop
  look dark; set_ diffLayoutUnified -bool true; start $N; preview; size 900 836; shot notebook-$l; stop
done
set_ markdownPreviewLayout -string page
look dark; set_ diffLayoutUnified -bool false; start $M; preview; size 760 1000; shot mdx-narrow; stop
start $D/old/bad.ipynb $D/new/bad.ipynb; preview; shot bad; stop
set_ markdownPreviewStyle -string tracked; set_ diffLayoutUnified -bool true
start $M; preview; size 900 1000; shot mdx-tracked; stop
set_ markdownPreviewStyle -string tinted; look light
start; key 'keystroke "," using command down'; sleep 2; ax click Text; sleep 2; shot settings; stop
