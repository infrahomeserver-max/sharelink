#!/usr/bin/env bash
# Saves the screenshots that the two halves of the emulator test put into their logs when they fail.
# First run scripts/ci-latest.sh. The pictures are target/screenshots/ci/failure-start.png and -use.png.
set -euo pipefail
OUT=target/screenshots/ci
mkdir -p "$OUT"
found=
for part in start use; do
  log="target/logs/ci-latest-emulator-$part.txt"
  if ! grep -qs -- '--- screenshot, PNG in base64' "$log"; then continue; fi
  # One long line after the heading, behind GitHub's time.
  grep -A 1 -- '--- screenshot, PNG in base64' "$log" | tail -n 1 | cut -d ' ' -f 2 | base64 -d > "$OUT/failure-$part.png"
  echo "saved $OUT/failure-$part.png"
  found=yes
done
if [ -z "$found" ]; then echo "no failure picture in the logs of the emulator test"; exit 1; fi
