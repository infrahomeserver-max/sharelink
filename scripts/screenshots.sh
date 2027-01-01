#!/usr/bin/env bash
# Draws the app's screens with invented data into target/screenshots/.
# Usage, from the project folder: bash scripts/screenshots.sh
#   bash scripts/screenshots.sh before   into target/screenshots/before/, to compare later
set -u
. scripts/env.sh
LOG="$SHARELINK_ROOT/target/logs/screenshots.log"
mkdir -p "$SHARELINK_ROOT/target/logs"
case "${1:-}" in
  '') FOLDER=target/screenshots ;;
  before) FOLDER=target/screenshots/before ;;
  *) echo "Usage: screenshots.sh [before]" >&2; exit 2 ;;
esac
export SCREENSHOTS="$SHARELINK_ROOT/$FOLDER"
rm -f "$SCREENSHOTS/accent.txt"
cd app || exit 1
if flutter test --no-pub tool/screenshots.dart > "$LOG" 2>&1; then
  echo "PASS  screenshots, in $FOLDER/"
else
  echo "FAIL  screenshots, see $LOG"
  tail -n 60 "$LOG"
  exit 1
fi
