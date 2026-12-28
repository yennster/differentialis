W=$D/deep; mkdir -p $W/1.0 $W/1.1
put() { mkdir -p "$(dirname "$W/$1")"; echo "$2" > "$W/$1"; }
for f in packages/core/src/parser/{lexer,tokens,grammar}.ts packages/core/src/index.ts packages/core/test/parser.test.ts packages/ui/src/components/buttons/{Primary,Secondary,Icon}.tsx packages/ui/src/theme.ts docs/guide/start.md docs/guide/install.md package.json README.md; do put 1.0/$f one; put 1.1/$f two; done
for f in docs/guide/install.md packages/core/src/parser/grammar.ts; do put 1.1/$f one; done
rm $W/1.1/packages/core/src/parser/tokens.ts; put 1.1/packages/core/src/parser/precedence.ts new; put 1.1/packages/ui/src/components/dialogs/confirm/Confirm.tsx new
ln -s ../README.md $W/1.1/docs/link.md
start $D/release-1.0 $D/release-1.1; sleep 2; ax click MissionControl.swift; shot flat 2
ax press Tree; shot tree 3
key 'key code 123'; shot left1 1; key 'key code 123'; shot left2 1; key 'key code 124'; key 'key code 125'; shot rightdown 1
ax press "Expand All"; ax press "Collapse All"; shot collapsed 2
key 'keystroke "r" using {command down, option down, shift down}'; dump menus
ax press "Sources/Rocket"; shot clickfolder 1
ax press "All" 1; shot tree-all 2; stop
start $W/1.0 $W/1.1; shot deep 3; ax press "Collapse All"; shot deep-collapsed 1
ax click "Filter files"; key 'keystroke "parser"'; shot deep-search 2
key 'keystroke "a" using command down'; key 'keystroke "zzz"'; shot deep-none 2; key 'keystroke "a" using command down'; key 'key code 51'; shot deep-cleared 2
size 900 700; ax press "Expand All"; shot deep-narrow 2; ax press Flat; shot deep-flat 2; stop
start $D/release-1.0 $D/release-1.0; shot identical 2; stop
look light; defaults write $ID folderListLayout tree; start $D/release-1.0 $D/release-1.1; ax click MissionControl.swift; shot tree-light 2; stop
