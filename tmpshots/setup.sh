source tmpshots/lib.sh
for t in ax mouse winid glide; do swiftc -O tmpshots/$t.swift -o /tmp/$t || exit 1; done
clang -fobjc-arc -framework AppKit -framework CoreGraphics tmpshots/vdisplay.m -o /tmp/vdisplay || exit 1
nohup /tmp/vdisplay > /tmp/vd.txt 2>&1 < /dev/null & sleep 8; cat /tmp/vd.txt
mkdir -p $D; python3 tmpshots/make2.py $D $WHICH; ls -la $D
defaults write $ID SUEnableAutomaticChecks -bool false; defaults write $ID SUHasLaunchedBefore -bool true
defaults write $ID ApplePersistenceIgnoreState -bool true; defaults write $ID appearanceMode -string dark
defaults write $ID imageDiffMode -int 4; defaults write com.apple.dock autohide -bool true; killall Dock
for _ in 1 2; do open -a "$BUNDLE"; sleep 14; kill -9 $(pgrep -x Differentialis | head -1); sleep 1; done; log ready
