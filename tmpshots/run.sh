#!/bin/bash
# Temporary: photographs the new screens on a GitHub Mac. Never merged.
OUT="$PWD/shots"; mkdir -p "$OUT"; ROOT="$PWD"
APP="$PWD/build/Build/Products/Debug/Differentialis.app/Contents/MacOS/Differentialis"
swiftc -O tmpshots/ax.swift -o /tmp/ax || exit 1
D=/tmp/demo; mkdir -p $D/shop/Sources $D/shop/Tests; cd $D/shop
git init -q -b main; git config user.name Demo; git config user.email demo@example.com
printf 'struct Cart {\n    var items: [Item] = []\n    var currentTotalPrice = 0\n\n    func isEmpty() -> Bool {\n        return items.count == 0\n    }\n}\n' > Sources/Cart.swift
printf '# Shop\n\nRun it:\n\n```swift\nlet cart = Cart()\n```\n' > README.md
printf 'func testCart() {}\n' > Tests/CartTests.swift
seq 1 40 | sed 's/.*/line &/' > notes.txt
git add .; git commit -qm "Add the cart"
printf 'struct Cart {\n    var items: [Item] = []\n    var currentTaxedPrice = 0\n\n    func isEmpty() -> Bool {\n        return items.isEmpty\n    }\n\n    func clear() {\n        items = []\n    }\n}\n' > Sources/Cart.swift
printf 'func testCart() {}\nfunc testClear() {}\n' > Tests/CartTests.swift; git add Tests
printf 'fn main() {\n    println!("hi");\n}\n' > Sources/main.rs
sed -i '' 's/line 7$/line seven/;s/line 20$/line twenty/' notes.txt
mkdir -p $D/a $D/b; for s in a b; do printf 'one\ntwo\n' > $D/$s/same.txt; done
printf 'x = 1\n' > $D/a/config.toml; printf 'x = 2\n' > $D/b/config.toml; printf 'new\n' > $D/b/added.py
printf 'body { color: red; }\n' > $D/a/style.css; printf 'body { color: blue; }\n' > $D/b/style.css
mkdir -p $D/m; cd $D/m
printf 'struct Cart {\n    var a = 1\n    var b = 2\n    var c = 3\n    // one\n    // two\n    // three\n    func total() -> Int { a + b }\n    // four\n    // five\n    func name() -> String { "cart" }\n}\n' > base.swift
sed 's/var a = 1/var a = 10/;s/a + b }/a + b + c }/;s/"cart"/"left cart"/' base.swift > left.swift
sed 's/var b = 2/var b = 20/;s/a + b }/a * b }/;s/"cart"/"right cart"/' base.swift > right.swift
printf 'caf\351 one\ntwo\nthree\n' > b.txt; printf 'caf\351 one\ntwo left\nthree\n' > l.txt; printf 'caf\303\251 one\ntwo \360\237\230\200\nthree\n' > r.txt
printf 'caf\351\none\ntwo\n' > $D/m/e1.txt; printf 'caf\351 l\none\ntwo\n' > $D/m/e2.txt; cp $D/m/e1.txt $D/m/e3.txt
printf 'import a\n\nx = {\n  "k": 1,\n}\n' > base.py; printf 'import a\nimport b\n\nx = {\n  "k": 1,\n}\n' > left.py; printf 'import a\nimport c\n\nx = {\n  "k": 1,\n}\n' > right.py
PID=
shot() { sleep "${2:-1.5}"; screencapture -x "$OUT/$1.png"; /tmp/ax $PID dump > "$OUT/$1.txt" 2>&1; }
ax() { echo "== $*"; /tmp/ax $PID "$@"; sleep 1; }
[ -x /opt/homebrew/bin/mergiraf ] || { printf '#!/bin/bash\nif [ "$1" = languages ]; then echo "*.py merge=mergiraf"; exit 0; fi\nprintf "import a\\nimport b\\nimport c\\n\\nx = {\\n  \\"k\\": 1,\\n}\\n"\n' > /tmp/mergiraf; chmod +x /tmp/mergiraf; sudo cp /tmp/mergiraf /usr/local/bin/mergiraf; /usr/local/bin/mergiraf merge; }
BUNDLE="${APP%/Contents/MacOS/*}"
front() { PID=$(pgrep -x Differentialis | head -1); osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $PID) to true"
  osascript -e "tell application \"System Events\" to tell (first process whose unix id is $PID) to tell window 1
set position to {8, 34}
set size to {1010, 660}
end tell"; sleep 1; }
start() { open -a "$BUNDLE" "$@"; sleep 5; front; }
probe() { echo "== probe $1"; shift; "$@"; sleep 12; PID=$(pgrep -x Differentialis | head -1); /tmp/ax $PID dump | head -4; stop; }
stop() { kill -9 $PID; sleep 1; }
defaults write com.apple.dock autohide -bool true; killall Dock
probe "no arguments" open -a "$BUNDLE"
probe "open --args repo" open "$BUNDLE" --args $D/shop
probe "open --args two folders" open "$BUNDLE" --args $D/a $D/b
probe "open -a repo" open -a "$BUNDLE" $D/shop
source "$ROOT/tmpshots/scenes.sh"
