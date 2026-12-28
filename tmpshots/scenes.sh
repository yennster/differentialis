W=$D/deep; mkdir -p $W/1.0 $W/1.1
put() { mkdir -p "$(dirname "$W/$1")"; echo "$2" > "$W/$1"; }
for f in packages/core/src/parser/{lexer,tokens,grammar}.ts packages/core/src/index.ts packages/core/test/parser.test.ts packages/ui/src/components/buttons/{Primary,Secondary,Icon}.tsx packages/ui/src/theme.ts docs/guide/start.md docs/guide/install.md package.json README.md; do put 1.0/$f one; put 1.1/$f two; done
for f in docs/guide/install.md packages/core/src/parser/grammar.ts; do put 1.1/$f one; done
rm $W/1.1/packages/core/src/parser/tokens.ts; put 1.1/packages/core/src/parser/precedence.ts new; put 1.1/packages/ui/src/components/dialogs/confirm/Confirm.tsx new
ln -s ../README.md $W/1.1/docs/link.md
start $D/release-1.0 $D/release-1.1; sleep 2; ax click MissionControl.swift; ax click Tree; shot tree 3
ax click "Sources/Rocket"; shot folder-closed 1; ax click "Sources/Rocket"; shot folder-open 1
key 'key code 125'; shot click-then-down 1; ax click "Tests/RocketTests"; key 'key code 124'; shot click-then-right 1
ax click "Mark as Reviewed"; ax click "Mark as Reviewed"; ax click "Collapse All"; shot reviewed 1; key 'keystroke "r" using {command down, option down}'; dump m
ax menu View "Next Unreviewed File"; shot next 1; stop
start $W/1.0 $W/1.1; ax click "Collapse All"; shot deep-collapsed 1
/tmp/mouse 450 873; sleep 1; key 'keystroke "parser"'; shot deep-search 2
key 'keystroke "zzz"'; shot deep-none 2; key 'keystroke "a" using command down'; key 'key code 51'; shot deep-cleared 2
ax click "Expand All"; echo three > $W/1.1/packages/core/src/parser/late.ts; ax click "packages/ui/src"; shot deep-watch 4; ax click Flat; shot deep-flat 2; stop
look light; start $D/release-1.0 $D/release-1.1; ax click Tree; ax click MissionControl.swift; shot tree-light 2; ax click "Sources/Rocket"; shot folder-light 1; stop
