for look in dark light; do
  defaults write $ID appearanceMode -string $look
  start $D/launch-v1/MissionControl.swift $D/launch-v2/MissionControl.swift; sleep 2
  ax press Edit; sleep 2; shot edit-$look
  if [ $look = dark ]; then
    click 1250 420; key 'key code 126 using command down'; screencapture -v -V 9 -x "$OUT/typing.mov" & sleep 2
    /tmp/keys type '/* typed '; sleep 1; shot edit-typed; key 'keystroke "z" using command down'; shot edit-undone; wait %2 2>/dev/null; sleep 3
  fi
  stop
  start $D/merge/LaunchConfig.base.swift $D/merge/LaunchConfig.left.swift $D/merge/LaunchConfig.right.swift; sleep 2
  ax press Result; sleep 1; shot result-$look; stop
done
defaults write $ID appearanceMode -string dark
start; key 'keystroke "t" using command down'; sleep 2
pbcopy < $D/launch-v1/MissionControl.swift; click 600 450; key 'keystroke "v" using command down'; shot paste; stop
# Large files: how long the main thread is busy per keystroke.
start /tmp/big/base.swift /tmp/big/left.swift; settle; mark enter edit; ax press Edit; settle; shot big-edit
click 1250 420; mark edit typing; /tmp/keys type 'abcdefghij'; settle; mark edit comment; /tmp/keys type '/*'; settle; shot big-edit-comment; stop
start /tmp/big/base.swift /tmp/big/left.swift /tmp/big/merge-right.swift; settle; mark enter result; ax press Result; settle; shot big-result
click 800 420; mark result typing; /tmp/keys type 'abcdefghij'; settle; mark result comment; /tmp/keys type '/*'; settle; shot big-result-comment; stop
