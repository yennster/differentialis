#!/usr/bin/env bash
#
# Publishes the GitHub release for the commit checked out here. CI (.github/workflows/ci.yml) runs:
#
#   release.sh plan                      Decides whether this commit is a release. Writes
#                                        `tag=vX.Y.Z` to $GITHUB_OUTPUT if so.
#   release.sh publish <dmg> <appcast>   Checks again and publishes it with these files, all at once.
#
#   EVENT    the GitHub event name. A push is a release if it changes MARKETING_VERSION in project.yml
#            (a pull request is checked as if it were pushed); a run started by hand is one if that
#            version was never released.
#   BEFORE   for a push, the commit main was at before it
#   GITHUB_REPOSITORY, GITHUB_OUTPUT, GH_TOKEN   as GitHub Actions sets them (publishing needs
#                                                contents: write)

set -euo pipefail

mode="${1:?usage: release.sh plan | publish <dmg> <appcast>}"
here="$(cd "$(dirname "$0")" && pwd)"
repo="repos/$GITHUB_REPOSITORY"

fail() { echo "::error::$1"; exit 1; }
nothing() { echo "Nothing to release: $1"; exit 0; }
version_of() {
    git show "$1:project.yml" | sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^" ]*\)"\{0,1\} *$/\1/p'
}

version="$(version_of HEAD)"
[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "'$version' isn't an X.Y.Z version."
tag="v$version"

latest="$(gh api "$repo/releases/latest" --jq .tag_name)" || fail "Couldn't look up the latest release."
[ "$latest" != "$tag" ] || nothing "$tag is already the latest release."

if [ "$mode" = plan ] && [ "$EVENT" != workflow_dispatch ]; then
    git cat-file -e "${BEFORE:-none}^{commit}" 2> /dev/null || BEFORE=HEAD^1
    if [ "$version" = "$(version_of "$BEFORE")" ]; then
        echo "::warning::$tag isn't released, and this push doesn't change the version. If no other run is releasing it, run CI by hand on main."
        exit 0
    fi
fi

newest="$(printf '%s\n%s\n' "${latest#v}" "$version" | sort -V | tail -n 1)"
[ "$newest" = "$version" ] || fail "$tag is older than the latest release, $latest."

existing="$(gh api "$repo/git/matching-refs/tags/$tag" --jq ".[] | select(.ref == \"refs/tags/$tag\") | .object.sha")"
[ -z "$existing" ] || fail "The tag $tag already exists, at $existing, without being the latest release. Delete it if it was left by a failed run."

grep -qE "^## \[${version//./\\.}\] — [0-9]{4}-[0-9]{2}-[0-9]{2}$" "$here/../CHANGELOG.md" \
    || fail "CHANGELOG.md has no dated section for $version."
notes="$(mktemp)"
trap 'rm -f "$notes"' EXIT
"$here/changelog.sh" "$version" > "$notes"
[ -s "$notes" ] || fail "CHANGELOG.md's section for $version is empty."

if [ "$mode" = plan ]; then
    echo "Releasing $tag."
    echo "tag=$tag" >> "$GITHUB_OUTPUT"
    exit 0
fi

dmg="${2:?}"
appcast="${3:?}"
[ -s "$dmg" ] && [ -s "$appcast" ] || fail "The DMG or the appcast is missing."
# Sparkle only warns when its key doesn't match the app's, and leaves the signature out.
for text in 'sparkle:edSignature="[^"]' "<sparkle:shortVersionString>${version//./\\.}</sparkle:shortVersionString>" \
    "/releases/download/${tag//./\\.}/$(basename "$dmg")\""; do
    grep -qE "$text" "$appcast" || fail "The appcast has no $text, so installed copies couldn't update."
done
cat >> "$notes" <<EOF

---
### Install
1. Download \`$(basename "$dmg")\` below and open it.
2. Drag **Differentialis** onto the **Applications** folder.
3. Signed with Developer ID and notarized by Apple — just open it.

After this version is installed, future updates install in-app from **Differentialis → Check for Updates…** — no more manual DMG downloads.
EOF
# gh keeps the release a draft until every file is uploaded.
gh release create "$tag" "$dmg" "$appcast" --repo "$GITHUB_REPOSITORY" --target "$(git rev-parse HEAD)" \
    --title "$tag" --notes-file "$notes" --latest \
    || fail "Couldn't publish $tag. If main's workflow files changed since this commit, GitHub refuses it: run CI by hand on main."
