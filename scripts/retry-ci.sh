#!/usr/bin/env bash
#
# Re-runs CI runs that failed only because GitHub had no Mac free: "The job was not acquired by
# Runner of type hosted even after multiple attempts". Such a job never got a runner and ran no
# step. A run where anything else failed is left alone. Used by .github/workflows/retry-ci.yml.
#
#   GITHUB_REPOSITORY, GH_TOKEN   as GitHub Actions sets them (needs actions: write)
#   DRY_RUN=1                     only say what it would re-run

set -euo pipefail

max_attempts=5
since="$(date -u -d '24 hours ago' +%Y-%m-%dT%H:%M:%SZ)"
repo="repos/$GITHUB_REPOSITORY"

gh api -X GET "$repo/actions/workflows/ci.yml/runs" -f status=failure -f created=">=$since" -F per_page=100 \
    --jq '.workflow_runs[] | [.id, .run_attempt, .event, .head_sha, .head_repository.full_name // "", .head_branch] | @tsv' |
while IFS=$'\t' read -r id attempt event sha head_repo branch; do
    # Jobs that didn't succeed, split into those that never got a runner and those that really failed.
    counts="$(gh api "$repo/actions/runs/$id/attempts/$attempt/jobs?per_page=100" --jq '
        [.jobs[] | select(.conclusion != "success" and .conclusion != "skipped")]
        | map((.runner_id // 0) == 0 and (.steps | length) == 0)
        | "\(map(select(.)) | length) \(map(select(. | not)) | length)"')"
    read -r unassigned failed <<< "$counts"
    if [ "$unassigned" -eq 0 ] || [ "$failed" -gt 0 ]; then
        echo "Run $id: really failed, left alone."
        continue
    fi
    if [ "$attempt" -ge "$max_attempts" ]; then
        echo "::warning::Run $id got no Mac in $attempt attempts; giving up."
        continue
    fi
    # Re-running an outdated pull request would cancel the run of its latest push (they share a
    # concurrency group), and a merged one's branch is gone.
    if [ "$event" != push ]; then
        head="$(gh api "repos/$head_repo/git/ref/heads/$branch" --jq .object.sha 2> /dev/null)" || head=""
        if [ "$head" != "$sha" ]; then
            echo "Run $id: no longer the latest commit of its branch, left alone."
            continue
        fi
    fi
    echo "Run $id: no Mac was free on attempt $attempt; re-running."
    [ -n "${DRY_RUN:-}" ] || gh api -X POST "$repo/actions/runs/$id/rerun-failed-jobs" > /dev/null \
        || echo "::warning::Couldn't re-run $id."
done
