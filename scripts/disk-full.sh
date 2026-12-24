#!/usr/bin/env bash
# Checks that a full disk gives a clear error, and that the transfer resumes.
# Usage, from the project folder, after `cargo build --release -p sharelink-cli`:
#   bash scripts/disk-full.sh            writing fails halfway, by a limit on file size
#   bash scripts/disk-full.sh <folder>   refused at the start, with an empty 64 MB disk
#                                        mounted there
set -eu
BIN="$PWD/target/release/sharelink"
WORK="$PWD/target/logs/disk-full"; rm -rf "$WORK"; mkdir -p "$WORK"
IN="${1:-$WORK/in}"
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$WORK"' EXIT
mkdir -p "$IN"

fail() { echo "FAIL  $1"; tail -n 5 "$WORK"/*.log; exit 1; }

wait_for() { # wait_for <what> <file>
  for _ in $(seq 1000); do
    if grep -q "$1" "$2" 2>/dev/null; then return; fi
    sleep 0.01
  done
  fail "no '$1' in $2"
}

# Bytes sent so far between programs on this machine.
network() { awk '$1 == "lo:" { print $10 }' /proc/net/dev; }

port() { sed -n 's/.*0\.0\.0\.0://p' "$1" | head -1; }

receive() { # receive <log> <file size limit in KiB>
  # Ignoring the signal turns the limit into an ordinary write error.
  (trap '' XFSZ; ulimit -f "$2"; exec "$BIN" --identity "$WORK/b" receive "$IN" --yes --once) > "$1" 2>&1 &
  RECEIVER=$!
  wait_for 'Listening on 0.0.0.0' "$1"
}

send() { timeout 60 "$BIN" --identity "$WORK/a" send "$WORK/file" --to receiver --addr "127.0.0.1:$1"; }

echo y | timeout 30 "$BIN" --identity "$WORK/b" pair --name receiver > "$WORK/pair.log" 2>&1 &
wait_for '^sharelink://' "$WORK/pair.log"
timeout 30 "$BIN" --identity "$WORK/a" pair "$(grep '^sharelink://' "$WORK/pair.log")" \
  --name sender --addr "127.0.0.1:$(port "$WORK/pair.log")" > /dev/null 2>&1
wait $!

head -c 40M /dev/urandom > "$WORK/file"
if [ $# -gt 0 ]; then
  head -c 40M /dev/zero > "$IN/filler"
  LIMIT=unlimited; EXPECTED='too little free space'
else
  LIMIT=20480; EXPECTED='too large for its disk'
fi

receive "$WORK/receive1.log" "$LIMIT"
if send "$(port "$WORK/receive1.log")" > "$WORK/send1.log" 2>&1; then fail "the first transfer should not fit"; fi
grep -q "$EXPECTED" "$WORK/send1.log" || fail "the sender was not told why"
echo "PASS  the sender is told: $(grep -o 'Error:.*' "$WORK/send1.log")"
kill $RECEIVER 2>/dev/null || true
wait $RECEIVER 2>/dev/null || true

if [ $# -gt 0 ]; then
  KEPT=0
  [ "$(ls -A "$IN")" = filler ] || fail "something was written"
else
  # Chunks arrive in any order, so the file can have holes. Its length would count those too.
  KEPT="$(du --block-size=1 "$IN"/.sharelink-*.part | cut -f1)"
  LENGTH="$(stat -c %s "$IN"/.sharelink-*.part)"
  [ "$KEPT" -gt 1000000 ] || fail "nothing was kept"
fi
echo "PASS  $KEPT bytes were kept, in a file with a length of ${LENGTH:-0}"
rm -f "$IN/filler"

receive "$WORK/receive2.log" unlimited
BEFORE="$(network)"
send "$(port "$WORK/receive2.log")" > "$WORK/send2.log" 2>&1 || fail "the second transfer failed"
wait $RECEIVER || fail "the receiver failed"
cmp "$WORK/file" "$IN/file" || fail "the files differ"
SENT=$(($(network) - BEFORE))
MISSING=$((40 * 1048576 - KEPT))
[ "$SENT" -ge "$MISSING" ] || fail "measured only $SENT bytes, which cannot be right"
# Up to 5 MB more for headers, answers and chunks in flight.
[ "$SENT" -lt $((MISSING + 5000000)) ] || fail "it sent $SENT bytes, so it did not resume"
echo "PASS  it completed with $SENT bytes on the network, and the file is identical"
rm -f "$IN/file"
