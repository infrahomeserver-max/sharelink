#!/usr/bin/env bash
# Runs a command that downloads tools for CI, up to 3 times, since servers now and then refuse one.
# Never for a build or a test: those must fail the first time. scripts/ci-retry-test.sh checks that.
# Usage: bash scripts/ci-retry.sh <command...>
set -u
if [ $# = 0 ]; then echo "Usage: ci-retry.sh <command...>" >&2; exit 2; fi
# Seconds before the second and the third try.
read -r -a WAITS <<< "${CI_RETRY_WAITS:-10 30}"

try=1
while true; do
  "$@" && exit 0
  code=$?
  if [ "$try" -gt ${#WAITS[@]} ]; then
    echo "download step gave up after $try tries, exit code $code: $*" >&2
    exit "$code"
  fi
  echo "download step, try $try failed with exit code $code, next one in ${WAITS[try - 1]} s: $*" >&2
  sleep "${WAITS[try - 1]}"
  try=$((try + 1))
done
