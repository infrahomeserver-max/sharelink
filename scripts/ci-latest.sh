#!/usr/bin/env bash
# Save the logs of the newest CI run, and print one line per job. Changes nothing on GitHub.
# Needs a signed-in gh, so it does not work in the sandbox.
# Usage, from the project folder: bash scripts/ci-latest.sh
set -euo pipefail
REPO=infrahomeserver-max/sharelink
LOGS=target/logs
mkdir -p "$LOGS"

run=$(gh run list -R "$REPO" --workflow CI --limit 1 --json databaseId --jq '.[].databaseId')
if [ -z "$run" ]; then echo "no CI run found"; exit 1; fi
status=$(gh run view "$run" -R "$REPO" --json status --jq .status)
if [ "$status" != completed ]; then echo "$status"; exit; fi

jobs="repos/$REPO/actions/runs/$run/jobs?per_page=100"
gh api "$jobs" > "$LOGS/ci-latest-jobs.json"
list=$(gh api "$jobs" --jq '.jobs[] | [.id, .conclusion,
  ((.completed_at | fromdateiso8601) - (.started_at | fromdateiso8601)), .name] | @tsv')

failed=0
while IFS=$'\t' read -r id conclusion seconds name; do
  # Job names contain spaces, brackets and slashes.
  file=$(tr -cs 'A-Za-z0-9._-' '-' <<< "$name")
  # A skipped job has no log.
  if [ "$conclusion" != skipped ]; then
    gh api "repos/$REPO/actions/jobs/$id/logs" > "$LOGS/ci-latest-${file%-}.txt" < /dev/null || failed=1
  fi
  echo "$name: $conclusion, $((seconds / 60))m $((seconds % 60))s"
done <<< "$list"
exit $failed
