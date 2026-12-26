#!/usr/bin/env bash
#
# Checks when scripts/publish-release.sh publishes, in a throwaway repository with a stand-in `gh`.

set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/repo/scripts"
cp "$scripts/publish-release.sh" "$scripts/changelog.sh" "$work/repo/scripts/"

cat > "$work/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
    *releases/latest*) echo "v0.8.0" ;;
    *matching-refs*) printf '%s' "${EXISTING_TAG:-}" ;;
    "release create"*)
        printf '%s\n' "$*" > "$CREATED"
        while [ "$1" != --notes-file ]; do shift; done
        cat "$2" > "$CREATED.notes" ;;
    *) echo "unexpected: gh $*" >&2; exit 1 ;;
esac
GH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" CREATED="$work/created" GITHUB_REPOSITORY=owner/app GITHUB_OUTPUT="$work/output"

cd "$work/repo"
git init -q
git config user.name Test
git config user.email test@example.com
git config commit.gpgsign false

commit() {   # version, changelog heading
    printf 'settings:\n  base:\n    MARKETING_VERSION: "%s"\n' "$1" > project.yml
    printf '# Changelog\n\n## [Unreleased]\n\n%s\n\n- A change.\n\n## [0.8.0] — 2026-12-24\n\n- Old.\n' "$2" > CHANGELOG.md
    git add -A
    git commit -q --allow-empty -m "$1"
}

check() {   # name, expected: publishes | nothing | fails
    rm -f "$CREATED" "$CREATED.notes"
    : > "$GITHUB_OUTPUT"
    local status=0 actual
    scripts/publish-release.sh > "$work/log" 2>&1 || status=$?
    if [ "$status" -ne 0 ]; then actual=fails; elif [ -s "$GITHUB_OUTPUT" ]; then actual=publishes; else actual=nothing; fi
    if [ "$actual" != "$2" ] || { [ "$actual" != publishes ] && [ -e "$CREATED" ]; }; then
        echo "FAIL: $1: expected $2, got $actual"
        cat "$work/log"
        exit 1
    fi
    echo "ok: $1"
}

commit 0.8.0 ""
commit 0.8.0 "## [0.9.0] — 2026-12-30"
check "same version" nothing

commit 0.9.0 "## [0.9.0] — 2026-12-30"
check "new version" publishes
grep -qxF "tag=v0.9.0" "$GITHUB_OUTPUT"
grep -qF -- "release create v0.9.0 --repo owner/app --target $(git rev-parse HEAD) " "$CREATED"
grep -qF -- "--latest=false" "$CREATED"
[ "$(cat "$CREATED.notes")" = "- A change." ]

EXISTING_TAG=abc check "tag already exists" fails

commit 0.9.0 "## [0.9.0] — 2026-12-30"
check "the commit after a release" nothing

commit 0.10.0 "## [0.10.0]"
check "undated changelog section" fails
commit 0.9.0 "## [0.9.0] — 2026-12-30"
commit 0.10.0 "## [0.10.0] — 2026-12-31"
check "0.10 after 0.9" publishes
commit 0.7.0 "## [0.7.0] — 2026-12-30"
check "older version" fails
commit 0.8.0 "## [0.8.0] — 2026-12-30"
check "already released version" fails
commit '1.0.0$(id)' "## [1.0.0] — 2026-12-30"
check "malformed version" fails
