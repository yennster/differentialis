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
pick "Initial commit" "Export as"; key 'key code 36'; sleep 6; wide export-panel
key 'keystroke "a" using command down'; key 'key code 53'; sleep 2
pick "Merge the orbit" "Export as"; key 'key code 36'; sleep 4; wide export-merge
key 'keystroke "g" using {command down, shift down}'; sleep 2; key 'keystroke "/tmp"'; key 'key code 36'; sleep 2; wide export-tmp; key 'key code 36'; sleep 3
ls -la /tmp/*.patch; f=$(ls /tmp/*-Merge-the-orbit-art.patch); check "Merge the orbit art" "$f"
pbcopy < /dev/null
pick "Add the cafe menu" "Copy as"; key 'key code 36'; sleep 6; wide not-utf8; key 'key code 53'; sleep 2
echo "clipboard after refusal: $(pbpaste | wc -c)"
pick "Trigger the build" "Copy as"; key 'key code 36'; sleep 4; wide empty; key 'key code 36'; sleep 1
wide after; stop
