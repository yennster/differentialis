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
look light; start $R; sleep 3; dump repo0
ax click "Merge the orbit"; sleep 3
pick "Merge the orbit" "Copy as"; wide menu; key 'key code 36'; sleep 3
pbpaste > /tmp/copied.patch; head -c 300 /tmp/copied.patch; check "Merge the orbit art" /tmp/copied.patch
pick "Support multi-stage" "Copy as"; key 'key code 36'; sleep 3; pbpaste > /tmp/copied2.patch; check "Support multi-stage" /tmp/copied2.patch
await() { for i in $(seq 1 60); do /tmp/ax $PID dump 2>/dev/null | grep -q "$1" && { echo "saw $1 after $i"; sleep 2; return; }; sleep 3; done; echo "NEVER SAW $1"; }
pick "Merge the orbit" "Export as"; key 'key code 36'; await "Cancel"; wide export-merge; dump export-merge
key 'keystroke "g" using {command down, shift down}'; sleep 3; key 'keystroke "/tmp"'; sleep 1; key 'key code 36'; sleep 3; wide export-tmp; key 'key code 36'; sleep 5
ls -la /tmp/*.patch; f=$(ls /tmp/*-Merge-the-orbit-art.patch); check "Merge the orbit art" "$f"
printf before | pbcopy
pick "Add the cafe menu" "Copy as"; key 'key code 36'; await "UTF-8"; wide not-utf8; key 'key code 53'; sleep 3
echo "clipboard after refusal: $(pbpaste)"
pick "Trigger the build" "Copy as"; key 'key code 36'; await "Nothing to put"; wide empty; key 'key code 36'; sleep 2
printf 'Uncommitted secret\n' >> $R/Tools/launch.sh; sleep 3
pick "Add orbit art" "Copy as"; key 'key code 36'; sleep 3; pbpaste > /tmp/copied3.patch; check "Add orbit art and" /tmp/copied3.patch; grep -c secret /tmp/copied3.patch
wide after; stop
