#!/usr/bin/env bash
# Run all of the app's tests, and list only what failed, with the reason. Quicker to read than
# scripts/app-check.sh, which also analyzes the code. Usage, from the project folder:
#   bash scripts/app-tests.sh
#   bash scripts/app-tests.sh app_test update_test   only these files
set -u
. scripts/env.sh
# One for each choice of files, so that two runs can go side by side.
LOG="$SHARELINK_ROOT/target/logs/app-tests-${1:-all}.log"
mkdir -p "$SHARELINK_ROOT/target/logs"
cd app || exit 1
files=()
for name in "$@"; do files+=("test/$name.dart"); done
if flutter test --no-pub -r failures-only "${files[@]}" > "$LOG" 2>&1; then
  tail -n 1 "$LOG"
  exit 0
fi
grep -E '\[E\]$|^The following|^  *Expected:|^Expected:|^  *Actual:|^  *Which:|^Bad state|^A RenderFlex|test/[a-z_]+\.dart[: ][0-9]+' "$LOG" \
  | cut -c 1-220 | head -n 200
tail -n 1 "$LOG"
exit 1
