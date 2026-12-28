preview() { ax click "View As"; sleep 1; key 'keystroke "pre"'; key 'key code 36'; sleep 16; }
set_() { defaults write $ID "$1" "${@:2}"; }
P="$D/old/basket.md $D/new/basket.md"
set_ markdownPreviewLayout -string page
look light; set_ diffLayoutUnified -bool false; start $P; preview; size 1307 960; shot drawings-split; pgrep -fl DifferentialisDrawing; stop
look dark; set_ diffLayoutUnified -bool true; start $P; preview; size 1000 1040; shot drawings-unified; stop
set_ diffLayoutUnified -bool false; look light; start $P; preview; size 640 1000; shot drawings-narrow; stop
set_ markdownPreviewStyle -string tracked; set_ diffLayoutUnified -bool true
start $P; preview; size 1000 1040; shot drawings-tracked; stop
set_ markdownPreviewStyle -string tinted; set_ markdownPreviewLayout -string cards; look dark; set_ diffLayoutUnified -bool false
start $P; preview; size 1307 960; shot drawings-cards; stop
codesign -dvv --entitlements - "$BUNDLE/Contents/XPCServices/DifferentialisDrawing.xpc"
ls -R "$BUNDLE/Contents/XPCServices" | head -60; du -sh "$BUNDLE/Contents/XPCServices"
ls ~/Library/Logs/DiagnosticReports | head
ls "$ROOT/build/SourcePackages/checkouts"; find "$ROOT" -name Package.resolved -path "*xcodeproj*" -exec cat {} +
