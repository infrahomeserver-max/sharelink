#!/usr/bin/env bash
# Takes the screenshots out of the emulator's log, which scripts/ci-latest.sh has saved before, and
# puts them into target/screenshots/ci/.
# Usage, from the project folder: bash scripts/ci-pictures.sh
set -euo pipefail
OUT=target/screenshots/ci
LOG=$(grep -l 'PICTURE [a-z-]* ' target/logs/ci-latest-* | head -n 1) || { echo "No log has pictures"; exit 1; }
mkdir -p "$OUT"
for name in $(grep -o 'PICTURE [a-z-]* ' "$LOG" | cut -d ' ' -f 2 | sort -u); do
  grep -o "PICTURE $name [A-Za-z0-9+/=]*" "$LOG" | cut -d ' ' -f 3 | base64 -d > "$OUT/$name.png"
  echo "$OUT/$name.png"
done
