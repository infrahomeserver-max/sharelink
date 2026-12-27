#!/usr/bin/env bash
# Waits until a CI run is finished, then prints its verdict and ends with its exit code. Only reads.
# Asks once a minute. This is the only place where waiting for CI in a loop is allowed.
# Usage: bash scripts/ci-wait.sh [commit or version tag] [minutes, 45, at most 60]
# If the time is over, it prints RUNNING and ends with 10. Codes: see scripts/ci-status.sh.
set -euo pipefail
cd "$(dirname "$0")/.."
MINUTES=${2:-45}
if [ $# -gt 2 ] || ! [[ "$MINUTES" =~ ^[1-9][0-9]?$ ]] || [ "$MINUTES" -gt 60 ]; then
  echo "Usage: ci-wait.sh [commit or version tag] [minutes, 1 to 60]" >&2
  exit 2
fi
WANT=()
if [ $# -gt 0 ]; then WANT=("$1"); fi

errors=0
for ((minute = 0; ; minute++)); do
  code=0
  answer=$(bash scripts/ci-status.sh "${WANT[@]}" 2>&1) || code=$?
  case $code in 0 | 2 | 3 | 10 | 20 | 21 | 30 | 40) errors=0 ;; *) errors=$((errors + 1)) ;; esac
  case $code in
    10) ;;
    # GitHub needs a moment after a push. Afterwards, there is none.
    3) if [ "$minute" -ge 5 ]; then break; fi ;;
    # A wrong argument stays wrong. A network problem may pass.
    0 | 2 | 20 | 21 | 30 | 40) break ;;
    *) if [ "$errors" -ge 5 ]; then break; fi ;;
  esac
  if [ "$minute" -ge "$MINUTES" ] || [ $SECONDS -ge $((MINUTES * 60)) ]; then
    answer+=$'\n'"The $MINUTES minutes are over."
    break
  fi
  # Now and then, so that a look at the output shows that it still waits.
  if [ $((minute % 10)) = 0 ]; then echo "waiting, minute $minute of $MINUTES: ${answer%%$'\n'*}"; fi
  sleep 60
done
echo "$answer"
exit "$code"
