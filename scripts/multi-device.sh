#!/usr/bin/env bash
# Sends a large file from one device to several at the same time, between
# processes on this machine. Reports time and peak memory of each.
# Usage, from the project folder, after `bash scripts/build-cli.sh`:
#   bash scripts/multi-device.sh [devices, 3] [MiB, 1024]
# Run nothing else meanwhile.
set -eu
BIN="$PWD/target/release/sharelink"
DEVICES="${1:-3}"
SIZE="${2:-1024}"
WORK="$PWD/target/multi-device"
rm -rf "$WORK"
mkdir -p "$WORK"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$WORK"' EXIT

wait_for() { # wait_for <what> <file>
  for _ in $(seq 1000); do
    if grep -q "$1" "$2" 2>/dev/null; then return; fi
    sleep 0.01
  done
  echo "FAIL  no '$1' in $2"; cat "$2"; exit 1
}

port() { sed -n 's/.*0\.0\.0\.0://p' "$1" | head -1; }
peak() { awk '/Maximum resident/ { print int($NF / 1024) " MB" }' "$1"; }

for n in $(seq "$DEVICES"); do
  mkdir "$WORK/in$n"
  echo y | timeout 30 "$BIN" --identity "$WORK/b$n" pair --name "device$n" > "$WORK/pair$n.log" 2>&1 &
  PAIRING=$!
  wait_for '^sharelink://' "$WORK/pair$n.log"
  timeout 30 "$BIN" --identity "$WORK/a" pair "$(grep '^sharelink://' "$WORK/pair$n.log")" \
    --name sender --addr "127.0.0.1:$(port "$WORK/pair$n.log")" > /dev/null 2>&1
  wait $PAIRING
done
head -c "${SIZE}M" /dev/urandom > "$WORK/big.bin"

RECEIVERS=()
for n in $(seq "$DEVICES"); do
  /usr/bin/time -v -o "$WORK/receive$n.time" "$BIN" --identity "$WORK/b$n" receive "$WORK/in$n" --yes --once \
    > "$WORK/receive$n.log" 2>&1 &
  RECEIVERS+=($!)
done
for n in $(seq "$DEVICES"); do wait_for 'Listening on 0.0.0.0' "$WORK/receive$n.log"; done

BEGIN="$(date +%s%N)"
SENDERS=()
for n in $(seq "$DEVICES"); do
  /usr/bin/time -v -o "$WORK/send$n.time" timeout 120 "$BIN" --identity "$WORK/a" send "$WORK/big.bin" \
    --to "device$n" --addr "127.0.0.1:$(port "$WORK/receive$n.log")" > "$WORK/send$n.log" 2>&1 &
  SENDERS+=($!)
done
FAILED=0
for pid in "${SENDERS[@]}" "${RECEIVERS[@]}"; do wait "$pid" || FAILED=1; done
MS=$((($(date +%s%N) - BEGIN) / 1000000))
echo "$DEVICES devices, $SIZE MiB each: $MS ms, $((DEVICES * SIZE * 1000 / MS)) MiB/s in total"
for n in $(seq "$DEVICES"); do
  echo "      device$n: peak memory sender $(peak "$WORK/send$n.time"), receiver $(peak "$WORK/receive$n.time")"
  cmp "$WORK/big.bin" "$WORK/in$n/big.bin" || FAILED=1
done
[ $FAILED = 0 ] && echo "PASS  all files are identical" || echo "FAIL  see above"
exit $FAILED
