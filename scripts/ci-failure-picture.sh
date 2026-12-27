#!/usr/bin/env bash
# Saves the screenshot that the emulator test puts into its log when it fails.
# First run scripts/ci-latest.sh. The picture is in target/screenshots/ci/failure.png.
set -euo pipefail
LOG=target/logs/ci-latest-emulator.txt
OUT=target/screenshots/ci/failure.png
mkdir -p "$(dirname "$OUT")"
if ! grep -q -- '--- screenshot, PNG in base64' "$LOG"; then echo "no failure picture in $LOG"; exit 1; fi
# One long line after the heading, behind GitHub's time.
grep -A 1 -- '--- screenshot, PNG in base64' "$LOG" | tail -n 1 | cut -d ' ' -f 2 | base64 -d > "$OUT"
echo "saved $OUT"
