#!/usr/bin/env bash
# Says in one word how the newest CI run of a commit went, and what to do next. Only reads.
# Needs a signed-in gh, so it does not work in the sandbox.
# Usage: bash scripts/ci-status.sh [commit or version tag]    default: the newest commit on main
# The commit is given in full or as at least 7 characters. For a tag, only the tag's own run counts.
# Verdicts and exit codes are in scripts/ci-verdict.sh. Exit code 3: there is no run (yet).
# What it read is in target/logs/ci/<run>/, with the full logs of failed jobs.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=infrahomeserver-max/sharelink
RUNS="repos/$REPO/actions/workflows/ci.yml/runs"
if [ $# -gt 1 ]; then echo "Usage: ci-status.sh [commit or version tag]" >&2; exit 2; fi
WANT=${1:-main}

# Nothing but these forms becomes a part of an address.
if [[ "$WANT" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  query="branch=$WANT&event=push"
elif [[ "$WANT" =~ ^([0-9a-f]{7,40}|main)$ ]]; then
  sha=$(gh api "repos/$REPO/commits/$WANT" --jq .sha)
  query="head_sha=$sha"
else
  echo "ci-status.sh: \"$WANT\" is no commit and no version tag" >&2
  exit 2
fi

id=$(gh api "$RUNS?$query&per_page=20" --jq '.workflow_runs | sort_by(.id) | .[-1].id // ""')
if [ -z "$id" ]; then
  echo "NO-RUN  there is no CI run for $WANT"
  echo "Next: right after a push, wait a minute. A push that changes only .md files never gets a run."
  exit 3
fi

DIR=target/logs/ci/$id
mkdir -p "$DIR"
# From an earlier attempt of the same run.
rm -f "$DIR"/log-*.txt "$DIR"/annotations-*.json "$DIR/newer.json"
gh api "repos/$REPO/actions/runs/$id" \
  --jq '{id, html_url, head_sha, head_branch, event, status, conclusion, run_attempt, created_at, updated_at}' > "$DIR/run.json"
# Each job as it was in its newest attempt.
gh api "repos/$REPO/actions/runs/$id/jobs?per_page=100" --jq '[.jobs[]
  | {id, name, status, conclusion, started_at, completed_at, runner_id, steps: [.steps[] | {name, conclusion}]}]' > "$DIR/jobs.json"

if [ "$(jq -r .status "$DIR/run.json")" = completed ]; then
  branch=$(jq -r .head_branch "$DIR/run.json")
  if [ "$(jq -r .conclusion "$DIR/run.json")" = cancelled ] && [[ "$branch" =~ ^[A-Za-z0-9._/-]+$ ]]; then
    gh api "$RUNS?branch=$branch&per_page=30" --jq '[.workflow_runs[] | {id, html_url, created_at}]' > "$DIR/newer.json"
  fi
  while read -r job steps; do
    # Neither is worth stopping for: without them, the verdict is the stricter one.
    gh api "repos/$REPO/check-runs/$job/annotations" --jq '[.[] | {message}]' > "$DIR/annotations-$job.json" || true
    if [ "$steps" -gt 0 ]; then
      gh api "repos/$REPO/actions/jobs/$job/logs" > "$DIR/log-$job.txt" || rm -f "$DIR/log-$job.txt"
    fi
  done < <(jq -r '.[] | select(.conclusion != "success" and .conclusion != "skipped") | "\(.id) \(.steps | length)"' "$DIR/jobs.json")
fi
exec bash scripts/ci-verdict.sh "$DIR"
