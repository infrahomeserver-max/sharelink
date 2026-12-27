#!/usr/bin/env bash
# Judges one CI run from files, and says what to do next. Asks nobody and changes nothing.
# scripts/ci-status.sh gets the files from GitHub, and scripts/ci-flow-test.sh has samples of them.
# Usage: bash scripts/ci-verdict.sh <folder>
# The folder has, as GitHub's API gives them: run.json, jobs.json (a list), newer.json (a list of
# later runs for the same branch), and per failed job annotations-<id>.json and log-<id>.txt.
# Exit codes: 0 green, 10 running, 20 no machine, 21 a server refused a download, 30 a real failure,
# 40 replaced by a newer run, 2 the files cannot be read.
set -euo pipefail
DIR=${1:?Usage: ci-verdict.sh <folder>}
if ! jq -e .id "$DIR/run.json" > /dev/null || ! jq -e 'type == "array"' "$DIR/jobs.json" > /dev/null; then
  echo "ci-verdict.sh: $DIR has no run" >&2
  exit 2
fi

run() { jq -r "$1 // \"\"" "$DIR/run.json"; }
ID=$(run .id)
URL=$(run .html_url)
REF=$(run .head_branch)
SHA=$(run '.head_sha[0:7]')
ATTEMPT=$(run .run_attempt)
RESULT=$(run .conclusion)
TAG=false
if [[ "$REF" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then TAG=true; fi

# One line for people, the same facts for scripts, and the state of each job.
verdict() { # verdict <word> <what it means>
  echo "$1  $2 ($SHA on $REF, attempt $ATTEMPT of $ATTEMPT)"
  echo "Run: $URL"
  jq -r '.[] | "  \(.conclusion // .status)\t\(.name)"' "$DIR/jobs.json" | sort | expand -t 16
}
next() { printf 'Next: %s\n' "$@"; }

# What a server says when it refuses. The word alone is not enough, since our own tests may print it.
REFUSED='status code (429|50[0234])|returned error: (429|50[0234])|https?://[^ ]+.*(429 Too Many Requests|50[234] [A-Z])|(429 Too Many Requests|50[234] [A-Z]).*https?://|[Rr]esponse from .?https?://.* got (429|50[0234])'

# The log of a failed step: from its heading to its error. The clean-up after it says nothing.
step_log() { # step_log <job>
  [ -f "$DIR/log-$1.txt" ] || return 0
  awk '
    /##\[group\]Run / && !ended { text = "" }
    !ended { text = text $0 "\n" }
    /##\[error\]/ { ended = 1 }
    END { printf "%s", text }
  ' "$DIR/log-$1.txt"
}

failed_step() { # failed_step <job>
  jq -r --argjson id "$1" '.[] | select(.id == $id)
    | [.steps[] | select(.conclusion != "success" and .conclusion != "skipped" and .conclusion != null) | .name][0] // "no step"' \
    "$DIR/jobs.json"
}

no_machine() { # no_machine <job>: whether it never got one
  jq -e --argjson id "$1" '.[] | select(.id == $id)
    | (.steps | length) == 0 and (.runner_id // 0) == 0' "$DIR/jobs.json" > /dev/null || return 1
  if grep -qiE 'not acquired by runner|capacity constraints' "$DIR/annotations-$1.json" 2> /dev/null; then return 0; fi
  # GitHub gives up after 15 minutes. Someone who cancels a run is rarely that exact.
  jq -e --argjson id "$1" '.[] | select(.id == $id)
    | (.completed_at | fromdateiso8601) - (.started_at | fromdateiso8601) | . >= 870 and . <= 960' \
    "$DIR/jobs.json" > /dev/null
}

refusal() { # refusal <job>: the line that proves it, or nothing
  local log
  log=$(step_log "$1")
  # Our tests and checks say FAIL, also if something else went wrong before.
  if grep -qE '(^|[^A-Za-z])FAIL  |test result: FAILED|Some tests failed' <<< "$log"; then return; fi
  if [[ "$(failed_step "$1")" =~ ^(Test|Lint|Format)$ ]]; then return; fi
  grep -E "$REFUSED" <<< "$log" | head -n 1 | cut -c 1-300 || true
}

if [ "$(run .status)" != completed ]; then
  verdict RUNNING "not finished yet"
  next "wait with: bash scripts/ci-wait.sh $(if $TAG; then echo "$REF"; else run .head_sha; fi)"
  exit 10
fi

mapfile -t FAILED < <(jq -r '.[] | select(.conclusion != "success" and .conclusion != "skipped") | .id' "$DIR/jobs.json")

if [ "$RESULT" = success ] && [ ${#FAILED[@]} = 0 ]; then
  # Never green without these, whatever else GitHub says.
  needed='["macos"]'
  if $TAG; then needed='["macos", "^package$", "^release$"]'; fi
  if jq -e --argjson needed "$needed" '[.[] | select(.conclusion == "success") | .name] as $passed
    | all($needed[]; . as $job | any($passed[]; test($job)))' "$DIR/jobs.json" > /dev/null; then
    verdict GREEN "every job passed, macOS included"
    if $TAG; then
      next "the release is published. Check it with: bash scripts/release-check.sh"
    else
      next "this commit is done. To publish it, the owner says \"release\". See docs/RELEASING.md"
    fi
    exit 0
  fi
  verdict REAL-FAILURE "GitHub says success, but a job that must run did not"
  next "do not run it again. Look at .github/workflows/ci.yml"
  exit 30
fi

if [ "$RESULT" = cancelled ] && ! jq -e 'any(.[]; .conclusion == "failure" or .conclusion == "timed_out")' "$DIR/jobs.json" > /dev/null; then
  # A newer push cancels a run at the moment it arrives.
  newer=$(jq -r --slurpfile run "$DIR/run.json" '($run[0].updated_at | fromdateiso8601) as $end
    | [.[] | select(.id > $run[0].id and (.created_at | fromdateiso8601) <= $end + 60)] | sort_by(.id) | .[0].html_url // ""' \
    "$DIR/newer.json" 2> /dev/null || true)
  if [ -n "$newer" ] || grep -qs 'higher priority waiting request' "$DIR"/annotations-*.json; then
    verdict SUPERSEDED "cancelled, because a newer push replaced it"
    next "nothing is wrong. The newer run is ${newer:-the newest one on $REF}"
    exit 40
  fi
fi

MACHINE=0
SERVER=0
PROOF=()
REAL=()
for id in "${FAILED[@]}"; do
  if no_machine "$id"; then MACHINE=$((MACHINE + 1)); continue; fi
  line=$(refusal "$id")
  if [ -n "$line" ]; then
    SERVER=$((SERVER + 1))
    PROOF+=("$(jq -r --argjson id "$id" '.[] | select(.id == $id) | .name' "$DIR/jobs.json"): $line")
  else
    REAL+=("$id")
  fi
done

if [ ${#REAL[@]} = 0 ] && [ $((MACHINE + SERVER)) -gt 0 ]; then
  if [ "$SERVER" = 0 ]; then
    verdict NO-MACHINE "$MACHINE job(s) never got a machine, and nothing else failed"
    next "open $URL, choose \"Re-run failed jobs\", then run scripts/ci-wait.sh again." \
      "only the owner does that. The rule for \"no machine\" allows it, also for a tag."
    exit 20
  fi
  verdict INFRA-REFUSED "an outside server refused a download in $SERVER job(s), and nothing of ours failed"
  printf 'Proof: %s\n' "${PROOF[@]}"
  if [ "$MACHINE" -gt 0 ]; then echo "Also: $MACHINE job(s) never got a machine"; fi
  if $TAG; then
    next "this is a tag, and nothing was published. A re-run is allowed only because the line above proves an outside refusal. The owner judges that line." \
      "if it convinces you: open $URL, choose \"Re-run failed jobs\", then run scripts/ci-wait.sh $REF again."
  else
    next "open $URL, choose \"Re-run failed jobs\", then run scripts/ci-wait.sh again." \
      "only the owner does that. The rule for a refused download allows it on main."
  fi
  exit 21
fi

verdict REAL-FAILURE "${#REAL[@]} job(s) failed or were cancelled, without an excuse from outside"
for id in "${REAL[@]}"; do
  echo "--- $(jq -r --argjson id "$id" '.[] | select(.id == $id) | "\(.name): \(.conclusion)"' "$DIR/jobs.json"), in step: $(failed_step "$id")"
  if [ -s "$DIR/log-$id.txt" ]; then
    # Our tests say FAIL, and then often add much more than 30 lines about it.
    step_log "$id" | grep -E '(^|Z )FAIL  |test result: FAILED' | head -n 10 | cut -c 1-300 || true
    echo "... the last 30 lines:"
    step_log "$id" | tail -n 30 | cut -c 1-300
    echo "Full log: $DIR/log-$id.txt"
  else
    echo "(no log)"
  fi
done
next "do not run it again."
if $TAG; then
  next "nothing was published. The tag stays. The fix is released as the next patch version."
else
  next "fix it, run bash scripts/ship.sh check, and push again."
fi
exit 30
