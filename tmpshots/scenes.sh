cd $R
git checkout -q -b art; mkdir -p Resources Tools; cp $D/art/orbit-v1.png Resources/orbit.png; cp $D/release-1.1/Resources/patch.png Resources/patch.png
printf '#!/bin/sh\necho launch\n' > Tools/launch.sh; chmod +x Tools/launch.sh; git mv CHANGELOG.md HISTORY.md
commit "$(date -v-1d +%Y-%m-%dT10:00:00)" "Add orbit art and a launch script"
git checkout -q main; export GIT_AUTHOR_DATE="$(date -v-1d +%Y-%m-%dT11:00:00)" GIT_COMMITTER_DATE="$(date -v-1d +%Y-%m-%dT11:00:00)"
git merge -q --no-ff -m "Merge the orbit art" art; unset GIT_AUTHOR_DATE GIT_COMMITTER_DATE
printf 'caf\351\n' > menu.txt; commit "$(date -v-1d +%Y-%m-%dT12:00:00)" "Add the cafe menu"
git commit -q --allow-empty -m "Trigger the build"
git log --oneline
cd "$ROOT"
check() { # subject file
  c=$(git -C $R log --format=%H --fixed-strings --grep="$1" | head -1); export GIT_INDEX_FILE=/tmp/check-index
  git -C $R read-tree "$c^1"; git -C $R apply --cached --whitespace=nowarn "$2"
  t=$(git -C $R write-tree); unset GIT_INDEX_FILE
  [ "$t" = "$(git -C $R rev-parse "$c^{tree}")" ] && echo "CHECK OK $1 ($(wc -c < "$2") bytes)" || echo "CHECK FAILED $1"; }
pick() { ax rclick "$1"; sleep 1; key "keystroke \"$2\""; }
wide() { screencapture -x -D 1 "$OUT/$1.png"; }
look light
watch() { for i in 1 2 3 4 5 6 7 8 9 10; do sleep 6; echo "$1 t=$((i*6)) $(/tmp/ax $PID dump 2>&1 | head -1) $(/tmp/winid $PID | tr '\n' ';') $(pgrep -fl -i openandsave | tr '\n' ';')"; wide "$1-$((i*6))"; done; }
echo "=== control: the existing Export > Unified Diff"
start $D/launch-v1/MissionControl.swift $D/launch-v2/MissionControl.swift; sleep 2
/tmp/ax $PID menu File "Unified Diff…" & sleep 1; watch control
key 'key code 53'; sleep 2; stop
echo "=== commit export"
start $R; sleep 3
pick "Merge the orbit" "Export as"; wide export-menu; key 'key code 36'; watch commit
key 'keystroke "g" using {command down, shift down}'; sleep 3; key 'keystroke "/tmp"'; sleep 1; key 'key code 36'; sleep 3; wide export-tmp; key 'key code 36'; sleep 5
ls -la /tmp/*.patch ~/Documents ~/Desktop
f=$(ls /tmp/*-Merge-the-orbit-art.patch ~/Documents/*orbit-art.patch 2>/dev/null | head -1); check "Merge the orbit art" "$f"
wide after; log show --last 5m --predicate 'process == "Differentialis" AND (eventMessage CONTAINS[c] "panel" OR eventMessage CONTAINS[c] "sandbox")' --style compact | tail -40
stop
