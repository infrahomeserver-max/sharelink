#!/usr/bin/env bash
# Takes the screenshots out of the logs of the emulator and the Linux app, which scripts/ci-latest.sh
# has saved before, and puts them into target/screenshots/ci/.
# Usage, from the project folder: bash scripts/ci-pictures.sh
set -euo pipefail
OUT=target/screenshots/ci
LOGS=$(grep -l 'PICTURE [a-z-]* ' target/logs/ci-latest-*.txt) || { echo "No log has pictures"; exit 1; }
mkdir -p "$OUT"
while read -r log; do
  for name in $(grep -o 'PICTURE [a-z-]* ' "$log" | cut -d ' ' -f 2 | sort -u); do
    grep -o "PICTURE $name [A-Za-z0-9+/=]*" "$log" | cut -d ' ' -f 3 | base64 -d > "$OUT/$name.png"
    echo "$OUT/$name.png"
  done
done <<< "$LOGS"
