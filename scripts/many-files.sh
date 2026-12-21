#!/usr/bin/env bash
# Sends a folder of many small files between two processes on this machine, and
# reports time and peak memory. Run it from the project folder, after
# `cargo build --release -p sharelink-cli`:
#   bash scripts/many-files.sh [number of files, 100000 if not given]
set -eu
BIN="$PWD/target/release/sharelink"
COUNT="${1:-100000}"
WORK="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$WORK"' EXIT
mkdir "$WORK/in" "$WORK/many"

wait_for() { # wait_for <what> <file>
  for _ in $(seq 1000); do
    if grep -q "$1" "$2" 2>/dev/null; then return; fi
    sleep 0.01
  done
  echo "FAIL  no '$1' in $2"; cat "$2"; exit 1
}

port() { sed -n 's/.*0\.0\.0\.0://p' "$1" | head -1; }
peak() { awk '/Maximum resident/ { print int($NF / 1024) " MB" }' "$1"; }

# Files of 1 to 6 bytes, in folders of 1000.
(cd "$WORK/many" && seq "$COUNT" | split -l 1 -a 6 -d - f &&
  for d in $(ls | cut -c1-4 | sort -u); do mkdir "d$d"; mv "$d"* "d$d/"; done)

echo y | timeout 30 "$BIN" --identity "$WORK/b" pair --name receiver > "$WORK/pair.log" 2>&1 &
wait_for '^sharelink://' "$WORK/pair.log"
timeout 30 "$BIN" --identity "$WORK/a" pair "$(grep '^sharelink://' "$WORK/pair.log")" \
  --name sender --addr "127.0.0.1:$(port "$WORK/pair.log")" > /dev/null 2>&1
wait $!

/usr/bin/time -v -o "$WORK/receive.time" "$BIN" --identity "$WORK/b" receive "$WORK/in" --yes --once \
  > "$WORK/receive.log" 2>&1 &
wait_for 'Listening on 0.0.0.0' "$WORK/receive.log"
BEGIN=$SECONDS
/usr/bin/time -v -o "$WORK/send.time" "$BIN" --identity "$WORK/a" send "$WORK/many" --to receiver \
  --addr "127.0.0.1:$(port "$WORK/receive.log")" > "$WORK/send.log" 2>&1 ||
  { echo "FAIL  sending"; tr '\r' '\n' < "$WORK/send.log" | tail -n 3; exit 1; }
wait $!
echo "$COUNT files in $((SECONDS - BEGIN)) s. Peak memory: sender $(peak "$WORK/send.time"), receiver $(peak "$WORK/receive.time")"
diff -r "$WORK/many" "$WORK/in/many" && echo "PASS  all files are identical"
[ -z "$(find "$WORK/in" -name '.sharelink-*' -print -quit)" ] || { echo "FAIL  temporary files left"; exit 1; }
