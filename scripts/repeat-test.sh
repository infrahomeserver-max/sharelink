#!/usr/bin/env bash
# Runs matching tests of one crate many times, to find ones that fail rarely.
# Usage, from the project folder:
#   bash scripts/repeat-test.sh <crate> <part of the test name> [times, 20 if not given]
# Stops at the first failure. Full output is in target/logs/repeat-test.log.
set -eu
. scripts/env.sh
LOG=target/logs/repeat-test.log
mkdir -p target/logs
for run in $(seq "${3:-20}"); do
  if ! cargo test --locked -p "$1" "$2" > "$LOG" 2>&1; then
    echo "FAIL  run $run, see $LOG"
    tail -n 40 "$LOG"
    exit 1
  fi
  # A name that matches nothing would otherwise pass.
  grep -q '^test .* ok$' "$LOG" || { echo "FAIL  no test matches '$2'"; exit 1; }
done
echo "PASS  ${3:-20} runs of '$2'"
