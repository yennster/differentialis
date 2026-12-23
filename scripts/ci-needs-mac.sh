#!/usr/bin/env bash
#
# Decides whether a CI run needs the Mac job, for the `plan` job in .github/workflows/ci.yml.
# Writes `mac=true|false` and `tree=<git tree>` to $GITHUB_OUTPUT. It says false only when sure:
# nothing the app or its tests are built from changed, or a Mac already passed this exact tree.
#
#   EVENT   the GitHub event name     BEFORE   for a push, the commit the branch was at before
#   GITHUB_REPOSITORY, GITHUB_OUTPUT, GH_TOKEN   as GitHub Actions sets them

set -euo pipefail

# Paths that can't change what the Mac job builds or tests. Everything else counts, including ci.yml.
no_mac='^(site/|docs/|tools/|\.agents/|[^/]+\.md$|LICENSE$|\.gitignore$|scripts/(check-site\.py|check-cli-wait\.sh|changelog\.sh|make-dmg\.sh|test-linux\.sh|retry-ci\.sh)$|\.github/workflows/(release|retry-ci)\.yml$)'

tree="$(git rev-parse 'HEAD^{tree}')"

decide() {   # mac=$1, because $2
    echo "mac=$1" >> "$GITHUB_OUTPUT"
    echo "tree=$tree" >> "$GITHUB_OUTPUT"
    echo "Needs a Mac: $1 ($2)" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
    exit 0
}

case "$EVENT" in
    pull_request) base='HEAD^1' ;;   # HEAD is the pull request merged into its base
    push) base="$BEFORE" ;;
    *) decide true "started by hand" ;;
esac

git rev-parse --quiet --verify "$base^{commit}" > /dev/null || decide true "nothing to compare with"
# --no-renames lists both ends of a move, so moving a file out of the app counts.
changed="$(git diff --name-only --no-renames "$base" HEAD)"
if ! grep -qvE "$no_mac" <<< "$changed"; then
    decide false "only the website, documentation, or scripts changed"
fi

# Records are trusted only from this repository's own branches: a fork's pull request can upload
# an artifact with any name.
passed="$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=mac-tested-$tree&per_page=100" --jq \
    '[.artifacts[] | select(.expired | not)
      | select(.workflow_run.head_repository_id == .workflow_run.repository_id)
      | .workflow_run.id][0] // empty')" || passed=""
if [ -n "$passed" ]; then
    decide false "these exact files passed in run $passed"
fi
decide true "the app or its tests changed"
