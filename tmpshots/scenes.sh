preview() { ax click "View As"; sleep 1; key 'keystroke "pre"'; key 'key code 36'; sleep 3; }
set_() { defaults write $ID "$1" "${@:2}"; }
P="$D/old/orchard.md $D/new/orchard.md"
set_ markdownPreviewLayout -string page
look light; set_ diffLayoutUnified -bool false; start $P; preview; size 1307 900; shot pictures-split; stop
look dark; set_ diffLayoutUnified -bool true; start $P; preview; size 1000 1040; shot pictures-unified
cp "$D/old/img/orchard.png" "$D/new/img/orchard.png"; sleep 4; shot pictures-replaced; stop
git -C "$ROOT" show HEAD:tmpshots/demo/new/img/orchard.png > "$D/new/img/orchard.png"
set_ diffLayoutUnified -bool false; look light; start $P; preview; size 640 900; shot pictures-narrow; stop
set_ markdownPreviewStyle -string tracked; set_ diffLayoutUnified -bool true
start $P; preview; size 1000 1040; shot pictures-tracked; stop
