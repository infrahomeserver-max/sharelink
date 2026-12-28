#!/usr/bin/env bash
# Runs one test, or a whole test file, many times to find failures that need a busy computer.
# Usage, from the project folder:
#   bash scripts/stress-test.sh <crate> <test file> <exact test name, or all> [at once, 8] [seconds, 60]
# Each worker stops at its first failure. Its output is in target/logs/stress/.
set -eu
# CI has its own tools.
if [ -d .toolchain ]; then . scripts/env.sh; fi
CRATE=$1 FILE=$2 NAME=$3 WORKERS=${4:-8} SECONDS_LONG=${5:-60}
ONLY=()
[ "$NAME" = all ] || ONLY=(--exact "$NAME")
LOGS=target/logs/stress
mkdir -p "$LOGS"
cargo test --locked -p "$CRATE" --test "$FILE" --no-run > "$LOGS/build.log" 2>&1 || { tail -n 40 "$LOGS/build.log"; exit 1; }
PROGRAM=$(sed -n 's/^ *Executable .*(\(.*\))$/\1/p' "$LOGS/build.log" | tail -n 1)
[ -x "$PROGRAM" ] || { echo "FAIL  no test program found, see $LOGS/build.log"; exit 1; }

worker() {
  local runs=0 end=$((SECONDS + SECONDS_LONG)) log="$LOGS/worker-$1.log"
  while [ "$SECONDS" -lt "$end" ]; do
    runs=$((runs + 1))
    # Written this way, since the old bash on macOS calls an empty list an error.
    if ! "$PROGRAM" ${ONLY[@]+"${ONLY[@]}"} > "$log" 2>&1; then
      echo "FAIL  worker $1, run $runs, see $log"
      grep "FAILED$" "$log" || true
      grep -A 4 "panicked at" "$log" || true
      return 1
    fi
    # A name that matches nothing would otherwise pass.
    grep -q '^test .* ok$' "$log" || { echo "FAIL  no test is called '$NAME'"; return 1; }
  done
  echo "PASS  worker $1, $runs runs"
}

PIDS=()
for n in $(seq "$WORKERS"); do
  worker "$n" &
  PIDS+=($!)
done
FAILED=0
for pid in "${PIDS[@]}"; do
  wait "$pid" || FAILED=1
done
exit $FAILED
