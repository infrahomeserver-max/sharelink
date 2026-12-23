#!/usr/bin/env bash
# Draws the app's screens with invented data into target/screenshots/.
# Usage, from the project folder: bash scripts/screenshots.sh
set -u
. scripts/env.sh
LOG="$SHARELINK_ROOT/target/logs/screenshots.log"
mkdir -p "$SHARELINK_ROOT/target/logs"
cd app || exit 1
if flutter test --no-pub tool/screenshots.dart > "$LOG" 2>&1; then
  echo "PASS  screenshots, in target/screenshots/"
else
  echo "FAIL  screenshots, see $LOG"
  tail -n 60 "$LOG"
  exit 1
fi
