#!/usr/bin/env bash
#
# Decides whether a CI run needs the Mac job, for the `plan` job in .github/workflows/ci.yml.
# Writes `mac=true|false` and `key=<hash>` to $GITHUB_OUTPUT. The key identifies the content of every
# file that can affect the Mac job; a pass is recorded as an artifact named mac-tested-<key>.
#
# It says false only when a Mac already passed the same files, or for a pull request that changes
# none of them. A push to main needs the record even when it changes only documentation, so it can't
# turn green on top of an app change that failed or never got a Mac.
#
#   EVENT   the GitHub event name
#   GITHUB_REPOSITORY, GITHUB_OUTPUT, GH_TOKEN   as GitHub Actions sets them

set -euo pipefail

# Paths that can't change what the Mac job builds or tests. Everything else counts, including ci.yml.
no_mac='^(site/|docs/|tools/|[.]agents/|[^/]+[.]md$|LICENSE$|[.]gitignore$|scripts/(check-site[.]py|check-cli-wait[.]sh|changelog[.]sh|make-dmg[.]sh|test-linux[.]sh|retry-ci[.]sh|(check-)?publish-release[.]sh)$|[.]github/workflows/(release|retry-ci)[.]yml$)'

# Hashes the mode, content, and path of the files that count in commit $1.
key_of() {
    git ls-tree -r "$1" | NO_MAC="$no_mac" awk -F'\t' '$2 !~ ENVIRON["NO_MAC"]' | git hash-object --stdin
}

key="$(key_of HEAD)"

decide() {   # mac=$1, because $2
    echo "mac=$1" >> "$GITHUB_OUTPUT"
    echo "key=$key" >> "$GITHUB_OUTPUT"
    echo "Needs a Mac: $1 ($2)" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
    exit 0
}

if [ "$EVENT" = workflow_dispatch ]; then decide true "started by hand"; fi

# HEAD is the pull request merged into its base, HEAD^1.
if [ "$EVENT" = pull_request ] && [ "$(key_of 'HEAD^1')" = "$key" ]; then
    decide false "this pull request changes nothing the app is built from"
fi

# Records are trusted only from this repository's own branches: a fork's pull request can upload
# an artifact with any name.
passed="$(gh api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=mac-tested-$key&per_page=100" --jq \
    '[.artifacts[] | select(.expired | not)
      | select(.workflow_run.head_repository_id == .workflow_run.repository_id)
      | .workflow_run.id][0] // empty')" || passed=""
if [ -n "$passed" ]; then
    decide false "the same files passed in run $passed"
fi
decide true "no Mac has passed these files"
