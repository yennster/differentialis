#!/usr/bin/env bash
#
# Publishes the GitHub release for the commit checked out here, if that commit changes
# MARKETING_VERSION in project.yml. Used by the `release` job in .github/workflows/ci.yml, which
# then builds the DMG. Writes `tag=vX.Y.Z` to $GITHUB_OUTPUT, or nothing when there's no release.
# The release isn't marked as the latest one: release.yml does that once its files are attached.
#
#   GITHUB_REPOSITORY, GITHUB_OUTPUT, GH_TOKEN   as GitHub Actions sets them (needs contents: write)

set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="repos/$GITHUB_REPOSITORY"

version_of() {
    git show "$1:project.yml" | sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^" ]*\)"\{0,1\} *$/\1/p'
}
fail() { echo "::error::$1"; exit 1; }

sha="$(git rev-parse HEAD)"
version="$(version_of HEAD)"
previous="$(version_of HEAD^1)"
if [ "$version" = "$previous" ]; then
    echo "The version is still $version; nothing to release."
    exit 0
fi

[[ "$version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] || fail "'$version' isn't an X.Y.Z version."
tag="v$version"

latest="$(gh api "$repo/releases/latest" --jq .tag_name)"
newest="$(printf '%s\n%s\n' "${latest#v}" "$version" | sort -V | tail -n 1)"
if [ "$latest" = "$tag" ] || [ "$newest" != "$version" ]; then
    fail "$tag isn't newer than the latest release, $latest."
fi

grep -qE "^## \[${version//./\\.}\] — [0-9]{4}-[0-9]{2}-[0-9]{2}$" "$here/../CHANGELOG.md" \
    || fail "CHANGELOG.md has no dated section for $version."
notes="$(mktemp)"
trap 'rm -f "$notes"' EXIT
"$here/changelog.sh" "$version" > "$notes"
[ -s "$notes" ] || fail "CHANGELOG.md's section for $version is empty."

existing="$(gh api "$repo/git/matching-refs/tags/$tag" --jq ".[] | select(.ref == \"refs/tags/$tag\") | .object.sha")"
if [ -n "$existing" ]; then
    fail "The tag $tag already exists, at $existing."
fi

gh release create "$tag" --repo "$GITHUB_REPOSITORY" --target "$sha" --title "$tag" \
    --notes-file "$notes" --latest=false
echo "tag=$tag" >> "$GITHUB_OUTPUT"
