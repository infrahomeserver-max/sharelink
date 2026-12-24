#!/usr/bin/env bash
# Runs a script many times, one after the other, to find failures that happen only sometimes.
# Usage, from the project folder: bash scripts/repeat.sh <times> <script> [its arguments]
# Every run happens, even after a failure. Full output is in target/logs/repeat/.
set -u
TIMES="$1"; shift
LOGS=target/logs/repeat
mkdir -p "$LOGS"
FAILED=0
for run in $(seq "$TIMES"); do
  if ! bash "$@" > "$LOGS/$run.log" 2>&1; then
    FAILED=$((FAILED + 1))
    echo "FAIL  run $run:"
  fi
  grep -E '^(PASS|FAIL)' "$LOGS/$run.log"
done
echo "$((TIMES - FAILED)) of $TIMES runs passed"
[ "$FAILED" = 0 ]
