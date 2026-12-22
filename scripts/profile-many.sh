#!/usr/bin/env bash
# Where does the time go when sending many small files? Runs the many-files
# transfer once plainly (CPU against wall time), then once under strace on
# each side (time per system call). Run from the project folder, after
# `cargo build --release -p sharelink-cli`, with nothing else running:
#   bash scripts/profile-many.sh [number of files, 10000 if not given]
# Results are in target/profile/: *.time (from /usr/bin/time) and *.strace.
set -eu
BIN="$PWD/target/release/sharelink"
COUNT="${1:-10000}"
OUT="$PWD/target/profile"
WORK="$OUT/work"
rm -rf "$OUT"
mkdir -p "$WORK/many"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$WORK"' EXIT

wait_for() { # wait_for <what> <file>
  for _ in $(seq 3000); do
    if grep -q "$1" "$2" 2>/dev/null; then return; fi
    sleep 0.01
  done
  echo "FAIL  no '$1' in $2"; cat "$2"; exit 1
}

port() { sed -n 's/.*0\.0\.0\.0://p' "$1" | head -1; }

# Files of 1 to 6 bytes, in folders of 1000, as in many-files.sh.
(cd "$WORK/many" && seq "$COUNT" | split -l 1 -a 6 -d - f &&
  for d in $(ls | cut -c1-4 | sort -u); do mkdir "d$d"; mv "$d"* "d$d/"; done)

echo y | timeout 30 "$BIN" --identity "$WORK/b" pair --name receiver > "$WORK/pair.log" 2>&1 &
wait_for '^sharelink://' "$WORK/pair.log"
timeout 30 "$BIN" --identity "$WORK/a" pair "$(grep '^sharelink://' "$WORK/pair.log")" \
  --name sender --addr "127.0.0.1:$(port "$WORK/pair.log")" > /dev/null 2>&1
wait $!

run() { # run <name> <wrapper for receiver...> -- <wrapper for sender...>
  local name="$1"; shift
  local recv=() send=()
  while [ "$1" != "--" ]; do recv+=("$1"); shift; done; shift
  send=("$@")
  rm -rf "$WORK/in"; mkdir "$WORK/in"
  "${recv[@]}" "$BIN" --identity "$WORK/b" receive "$WORK/in" --yes --once \
    > "$WORK/receive.log" 2>&1 &
  wait_for 'Listening on 0.0.0.0' "$WORK/receive.log"
  local begin=$SECONDS
  "${send[@]}" "$BIN" --identity "$WORK/a" send "$WORK/many" --to receiver \
    --addr "127.0.0.1:$(port "$WORK/receive.log")" > "$WORK/send.log" 2>&1 ||
    { echo "FAIL  sending"; tr '\r' '\n' < "$WORK/send.log" | tail -n 3; exit 1; }
  wait $!
  echo "$name: $COUNT files in $((SECONDS - begin)) s"
  diff -r -q "$WORK/many" "$WORK/in/many" > /dev/null || { echo "FAIL  files differ"; exit 1; }
}

run plain /usr/bin/time -v -o "$OUT/receive.time" -- /usr/bin/time -v -o "$OUT/send.time"
run strace strace -c -w -f -o "$OUT/receive.strace" -- strace -c -w -f -o "$OUT/send.strace"
