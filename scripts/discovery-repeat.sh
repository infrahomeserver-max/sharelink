#!/usr/bin/env bash
# Repeat the discovery test, to find failures that happen only sometimes.
# One at a time, because devices of two tests on one network would find each other.
# Each run takes about 11 seconds.
# Usage, from the project folder: bash scripts/discovery-repeat.sh [runs, 24 if left out]
set -u
RUNS="${1:-24}"
# GitHub's machine has its own Rust.
if [ -d .toolchain ]; then . scripts/env.sh; fi
LOGS=target/logs/discovery
mkdir -p "$LOGS"
TEST=(cargo test --locked -p sharelink-net --test discovery)

# Whether devices find each other depends on these.
ip -br addr
"${TEST[@]}" --no-run || exit 1

failed=0
for run in $(seq "$RUNS"); do
  # A log for each process, so that this script can run twice at once.
  log="$LOGS/$$-$run.log"
  if ! "${TEST[@]}" > "$log" 2>&1; then
    failed=$((failed + 1))
    echo "FAIL  run $run"
    grep -A 3 panicked "$log"
  fi
done
echo "$((RUNS - failed)) of $RUNS runs passed"
[ "$failed" = 0 ]
