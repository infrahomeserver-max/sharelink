#!/usr/bin/env bash
# Is the working tree slower than an earlier commit at sending one 1 GiB file?
# Usage, from the project folder:
#   bash scripts/compare-speed.sh build <commit>   builds that commit in target/compare/
#   bash scripts/compare-speed.sh run [times, 5]   alternates both versions
# Before `run`: `bash scripts/build-cli.sh`, and run nothing else meanwhile.
set -eu
. scripts/env.sh
BASE="$PWD/target/compare"
WORK="$BASE/work"

if [ "$1" = build ]; then
  rm -rf "$BASE/source"
  mkdir -p "$BASE/source"
  git archive --output "$BASE/source.tar" "$2"
  tar -xf "$BASE/source.tar" -C "$BASE/source"
  cd "$BASE/source"
  CARGO_TARGET_DIR="$BASE/target" cargo build --release --locked -p sharelink-cli
  exit
fi

rm -rf "$WORK"
mkdir -p "$WORK/in"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$WORK"' EXIT

wait_for() { # wait_for <what> <file>
  for _ in $(seq 1000); do
    if grep -q "$1" "$2" 2>/dev/null; then return; fi
    sleep 0.01
  done
  echo "FAIL  no '$1' in $2"; cat "$2"; exit 1
}

port() { sed -n 's/.*0\.0\.0\.0://p' "$1" | head -1; }

NEW="$PWD/target/release/sharelink"
OLD="$BASE/target/release/sharelink"
echo y | timeout 30 "$NEW" --identity "$WORK/b" pair --name receiver > "$WORK/pair.log" 2>&1 &
wait_for '^sharelink://' "$WORK/pair.log"
timeout 30 "$NEW" --identity "$WORK/a" pair "$(grep '^sharelink://' "$WORK/pair.log")" \
  --name sender --addr "127.0.0.1:$(port "$WORK/pair.log")" > /dev/null 2>&1
wait $!
head -c 1G /dev/urandom > "$WORK/big.bin"

run() { # run <name> <program>
  sync -f "$WORK"
  "$2" --identity "$WORK/b" receive "$WORK/in" --yes --once > "$WORK/receive.log" 2>&1 &
  wait_for 'Listening on 0.0.0.0' "$WORK/receive.log"
  local begin
  begin="$(date +%s%N)"
  timeout 120 "$2" --identity "$WORK/a" send "$WORK/big.bin" --to receiver \
    --addr "127.0.0.1:$(port "$WORK/receive.log")" > "$WORK/send.log" 2>&1
  wait $!
  echo "$1: $((($(date +%s%N) - begin) / 1000000)) ms"
  rm -f "$WORK/in/big.bin"
}

# The order changes each time, since the second run of a pair can be slower.
for pair in $(seq "${2:-5}"); do
  if [ $((pair % 2)) = 0 ]; then
    run old "$OLD"
    run new "$NEW"
  else
    run new "$NEW"
    run old "$OLD"
  fi
done
