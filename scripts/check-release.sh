#!/usr/bin/env bash
#
# Checks when scripts/release.sh releases, in a throwaway repository with a stand-in `gh`.

set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo/scripts"
cp "$scripts/release.sh" "$scripts/changelog.sh" "$work/repo/scripts/"

cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
if [ -n "${API_DOWN:-}" ]; then exit 1; fi
case "$*" in
    "api repos/owner/app/releases/latest --jq "*) echo "{\"tag_name\": \"$LATEST\"}" | jq -r "$4" ;;
    "api repos/owner/app/git/matching-refs/tags/"*) echo "$TAGS" | jq -r "$4" ;;
    "release create"*)
        printf '%s\n' "$*" > "$CREATED"
        while [ "$1" != --notes-file ]; do shift; done
        cat "$2" > "$CREATED.notes"
        echo "https://github.com/owner/app/releases" ;;
    *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
GH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" CREATED="$work/created" GITHUB_REPOSITORY=owner/app GITHUB_OUTPUT="$work/output"
export LATEST=v0.8.0 TAGS='[]' EVENT=push BEFORE=HEAD^1

cd "$work/repo"
git init -q
git config user.name Test
git config user.email test@example.com
git config commit.gpgsign false
echo dmg > "$work/App.dmg"
feed() {   # signature, version
    echo "<sparkle:shortVersionString>$2</sparkle:shortVersionString> <enclosure url=\"https://github.com/owner/app/releases/download/v$2/App.dmg\" sparkle:edSignature=\"$1\"/>" > "$work/appcast.xml"
}
feed abc 0.9.0

commit() {   # version, changelog heading, entry
    printf 'settings:\n  base:\n    MARKETING_VERSION: "%s"\n' "$1" > project.yml
    printf '# Changelog\n\n## [Unreleased]\n\n%s\n\n%s\n\n## [0.8.0] — 2026-12-24\n\n- Old.\n' "$2" "${3-- A change.}" > CHANGELOG.md
    git add -A
    git commit -q --allow-empty -m "$1"
}

check() {   # name, exit status, text in the log, arguments
    local name="$1" expected="$2" text="$3" status=0
    shift 3
    rm -f "$CREATED" "$CREATED.notes"
    : > "$GITHUB_OUTPUT"
    scripts/release.sh "$@" > "$work/log" 2>&1 || status=$?
    if [ "$status" -ne "$expected" ] || ! grep -qF -- "$text" "$work/log"; then
        echo "FAIL: $name: status $status, expected $expected with \"$text\""
        cat "$work/log"
        exit 1
    fi
    if [ "$text" != "Releasing v" ] && [ -s "$GITHUB_OUTPUT" ]; then echo "FAIL: $name: planned a release"; exit 1; fi
    if [ "$text" != "https://" ] && [ -e "$CREATED" ]; then echo "FAIL: $name: published a release"; exit 1; fi
    echo "ok: $name"
}
expect() { "$@" || { echo "FAIL: $*"; exit 1; }; }
publish=(publish "$work/App.dmg" "$work/appcast.xml")

commit 0.8.0 ""
commit 0.8.0 ""
check "released version" 0 "already the latest" plan
check "publishing twice" 0 "already the latest" "${publish[@]}"

commit 0.9.0 "## [0.9.0] — 2026-12-30"
bump="$(git rev-parse HEAD)"
check "version bump" 0 "Releasing v" plan
expect grep -qxF "tag=v0.9.0" "$GITHUB_OUTPUT"
check "publish" 0 "https://" "${publish[@]}"
expect grep -qF -- "release create v0.9.0 $work/App.dmg $work/appcast.xml --repo owner/app --target $bump " "$CREATED"
expect grep -qE -- " --latest$" "$CREATED"
expect grep -qxF -- "- A change." "$CREATED.notes"
expect grep -qF "Download \`App.dmg\`" "$CREATED.notes"
if grep -qF -- "- Old." "$CREATED.notes"; then echo "FAIL: notes of another version"; exit 1; fi

feed "" 0.9.0
check "unsigned appcast" 1 "edSignature" "${publish[@]}"
feed abc 0.8.0
check "appcast of another version" 1 "shortVersionString" "${publish[@]}"
feed abc 0.9.0
BEFORE=0000000000000000000000000000000000000000 check "bump after an unknown commit" 0 "Releasing v" plan
BEFORE='' EVENT=pull_request check "pull request with a bump" 0 "Releasing v" plan
API_DOWN=1 check "GitHub doesn't answer" 1 "Couldn't look up the latest release" plan
check "missing appcast" 1 "is missing" publish "$work/App.dmg" "$work/none.xml"
TAGS='[{"ref": "refs/tags/v0.9.0", "object": {"sha": "abc"}}]' check "tag exists" 1 "already exists, at abc" plan
TAGS='[{"ref": "refs/tags/v0.9.0-beta", "object": {"sha": "abc"}}]' check "longer tag exists" 0 "Releasing v" plan
LATEST=v0.9.1 check "a newer release came out meanwhile" 1 "older than the latest" "${publish[@]}"
LATEST=v0.10.0 check "0.9 after 0.10" 1 "older than the latest" plan

commit 0.9.0 "## [0.9.0] — 2026-12-30"
check "push after an unreleased bump" 0 "::warning::v0.9.0 isn't released" plan
BEFORE="$bump^1" check "bump followed by another commit in one push" 0 "Releasing v" plan
BEFORE=0000000000000000000000000000000000000000 check "unknown previous commit" 0 "::warning::" plan
EVENT=workflow_dispatch check "started by hand, unreleased" 0 "Releasing v" plan

commit 0.10.0 "## [0.10.0]"
EVENT=pull_request check "undated changelog section" 1 "no dated section" plan
commit 0.11.0 "## [0.11.0] — 2026-12-31" ""
check "empty changelog section" 1 "is empty" plan
commit 0.12.0 "## [0.12.0] — 2026-12-31"
LATEST=v0.9.0 check "0.12 after 0.9" 0 "Releasing v" plan
for bad in '1.0.0$(id)' 1.0 01.0.0 1.0.0-beta; do
    commit "$bad" "## [$bad] — 2026-12-31"
    check "malformed version $bad" 1 "isn't an X.Y.Z version" plan
done
