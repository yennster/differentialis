preview() { ax click "View As"; sleep 1; key 'keystroke "pre"'; key 'key code 36'; sleep 16; }
set_() { defaults write $ID "$1" "${@:2}"; }
P="$D/old/basket.md $D/new/basket.md"
set_ markdownPreviewLayout -string page
look light; set_ diffLayoutUnified -bool false; start $P; preview; size 1307 960; shot drawings-split; pgrep -fl DifferentialisDrawing; stop
log show --last 3m --predicate 'eventMessage CONTAINS "DRAWTRACE"' --style compact | cut -c1-260
codesign -dvv --entitlements - "$BUNDLE/Contents/XPCServices/DifferentialisDrawing.xpc"
ls -R "$BUNDLE/Contents/XPCServices" | head -60; du -sh "$BUNDLE/Contents/XPCServices"
ls ~/Library/Logs/DiagnosticReports | head
ls "$ROOT/build/SourcePackages/checkouts"; find "$ROOT" -name Package.resolved -path "*xcodeproj*" -exec cat {} +
