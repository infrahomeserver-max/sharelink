#!/bin/bash
# Starts the desktop app, and checks that the Rust core creates its key and that the app keeps
# running. It does not look at the screen. Made for GitHub's machines.
# Usage: desktop-smoke.sh <command that starts the app>
set -uo pipefail
FOLDER=$(mktemp -d)
mkdir "$FOLDER/data"
export HOME="$FOLDER" XDG_DATA_HOME="$FOLDER/data" LOCALAPPDATA="$FOLDER/data"
if command -v cygpath > /dev/null; then LOCALAPPDATA=$(cygpath -w "$FOLDER/data"); fi

"$@" > "$FOLDER/log" 2>&1 &
APP=$!
trap 'kill $APP 2>/dev/null' EXIT

for _ in $(seq 60); do
  key=$(find "$FOLDER" -name device.key 2>/dev/null)
  if [ -n "$key" ] || ! kill -0 $APP 2>/dev/null; then break; fi
  sleep 1
done
# A crash shortly after the start counts as a failure too.
sleep 5
if [ -n "$key" ] && kill -0 $APP 2>/dev/null; then
  echo "PASS  the app starts"
  # A plain key has 32 bytes. On Windows it must be encrypted, which makes it longer.
  size=$(wc -c < "$key")
  if ! command -v cygpath > /dev/null; then exit 0; fi
  if [ "$size" -gt 32 ]; then echo "PASS  the key is encrypted"; exit 0; fi
  echo "FAIL  the key file has $size bytes, so it is not encrypted"
  exit 1
fi
echo "FAIL  key: ${key:-none}, still running: $(kill -0 $APP 2>/dev/null && echo yes || echo no)"
tail -50 "$FOLDER/log"
exit 1
