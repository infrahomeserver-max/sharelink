#!/usr/bin/env bash
# Makes the icons of all platforms from the pictures in assets/icon/, with Flutter only.
# Usage, from the project folder: bash scripts/icons.sh
set -u
. scripts/env.sh
LOG="$SHARELINK_ROOT/target/logs/icons.log"
mkdir -p "$SHARELINK_ROOT/target/logs"
cd app || exit 1
if flutter test --no-pub tool/icons.dart > "$LOG" 2>&1; then
  grep ' bytes  ' "$LOG"
  echo "PASS  icons"
else
  echo "FAIL  icons, see $LOG"
  tail -n 60 "$LOG"
  exit 1
fi
