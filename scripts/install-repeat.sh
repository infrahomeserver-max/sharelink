#!/usr/bin/env bash
# Runs the tests of replacing the app many times, to find ones that fail rarely.
# They have no test harness, so scripts/repeat-test.sh cannot run them.
# Usage, from the project folder: bash scripts/install-repeat.sh [times, 10 if not given]
# Stops at the first failure. Output of the last run: target/logs/install-repeat.log.
set -eu
. scripts/env.sh
LOG=target/logs/install-repeat.log
mkdir -p target/logs
for run in $(seq "${1:-10}"); do
  if ! cargo test --locked -p sharelink-core --test install > "$LOG" 2>&1; then
    echo "FAIL  run $run, see $LOG"
    tail -n 30 "$LOG"
    exit 1
  fi
done
echo "PASS  ${1:-10} runs"
