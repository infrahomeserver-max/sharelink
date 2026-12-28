#!/usr/bin/env bash
# Tests the release build as two processes on this machine.
# Usage, from the project folder: bash scripts/e2e.sh
# Every check runs, even if an earlier one fails.
set -u
BIN="$PWD/target/release/sharelink"
WORK="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT
FAILED=0
KILLS="${KILLS:-10}"

check() { # check <name> <command...>
  local name="$1"; shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; FAILED=1; fi
}

wait_for() { # wait_for <seconds> <command...>, polling every 10 ms
  local end=$((SECONDS + $1)); shift
  until "$@"; do [ $SECONDS -lt $end ] || return 1; sleep 0.01; done
}

ready() { grep -q 'Listening on 0.0.0.0' "$WORK/receive.log"; }

start_receiver() {
  : > "$WORK/receive.log"
  "$BIN" --identity "$WORK/b" receive "$WORK/in" --yes "$@" > "$WORK/receive.log" 2>&1 &
  RECEIVER=$!
  wait_for 10 ready || { echo "receiver did not start"; cat "$WORK/receive.log"; }
  PORT="$(sed -n 's/.*0\.0\.0\.0://p' "$WORK/receive.log" | head -1)"
}

send() { timeout 120 "$BIN" --identity "$WORK/a" send "$1" --to receiver --addr "127.0.0.1:$PORT"; }

journal_size() { stat -c %s "$WORK"/in/.sharelink-*.journal 2>/dev/null || echo 0; }
journal_over() { [ "$(journal_size)" -gt "$1" ]; }
link_shown() { grep -q '^sharelink://' "$WORK/pair.log"; }

mkdir "$WORK/in"
A="$("$BIN" --identity "$WORK/a" id)"
B="$("$BIN" --identity "$WORK/b" id)"
check "private key is readable only by its owner" test "$(stat -c %a "$WORK/a/device.key")" = 600
check "so is its folder" test "$(stat -c %a "$WORK/a")" = 700

echo "--- a key that others can read"
OLD="$("$BIN" --identity "$WORK/c" id)"
chmod 644 "$WORK/c/device.key"
"$BIN" --identity "$WORK/c" id > "$WORK/key.log" 2>&1
check "is refused" test $? -ne 0
check "with the way out" grep -q 'start-over' "$WORK/key.log"
"$BIN" --identity "$WORK/c" start-over < /dev/null > /dev/null 2>&1
check "is kept without a yes" test "$(stat -c %a "$WORK/c/device.key")" = 644
echo y | "$BIN" --identity "$WORK/c" start-over > "$WORK/key.log" 2>&1
check "starting over works" test $? -eq 0
NEW="$("$BIN" --identity "$WORK/c" id)"
check "and gives another ID" test -n "$NEW" -a "$NEW" != "$OLD"

head -c 1G /dev/urandom > "$WORK/big.bin"

echo "--- pairing by link"
echo y | timeout 60 "$BIN" --identity "$WORK/b" pair --name receiver > "$WORK/pair.log" 2>&1 &
PAIRING=$!
wait_for 10 link_shown
PORT="$(sed -n 's/.*0\.0\.0\.0://p' "$WORK/pair.log" | head -1)"
check "joining works" timeout 60 "$BIN" --identity "$WORK/a" pair "$(grep '^sharelink://' "$WORK/pair.log")" \
  --name sender --addr "127.0.0.1:$PORT"
wait $PAIRING
check "showing the link works" test $? -eq 0
check "both sides list each other" test "$("$BIN" --identity "$WORK/a" devices | grep -c "$B.*receiver")$(
  "$BIN" --identity "$WORK/b" devices | grep -c "$A.*sender")" = 11

echo "--- 1 GiB, three runs"
for run in 1 2 3; do
  start_receiver --once
  send "$WORK/big.bin" 2>&1 | tr '\r' '\n' | grep '^Sent'
  wait $RECEIVER
  check "run $run: identical file" cmp "$WORK/big.bin" "$WORK/in/big.bin"
  rm -f "$WORK/in/big.bin"
done

echo "--- receiver killed $KILLS times at random points"
for _ in $(seq "$KILLS"); do
  start_receiver
  send "$WORK/big.bin" > /dev/null 2>&1 &
  SENDER=$!
  # Each round gets further than the last. 1024 chunks need 45 kB of journal.
  wait_for 20 journal_over $(($(journal_size) + RANDOM % 5000 + 100))
  kill -9 $RECEIVER 2>/dev/null
  pkill -9 -P $SENDER 2>/dev/null
  wait $RECEIVER $SENDER 2>/dev/null
  rm -f "$WORK/in/big.bin"
done
start_receiver --once
check "transfer completes after the kills" send "$WORK/big.bin" 2> /dev/null
wait $RECEIVER
check "identical file after the kills" cmp "$WORK/big.bin" "$WORK/in/big.bin"
check "no temporary files left" test "$(find "$WORK/in" -name '.sharelink-*' | wc -l)" = 0
rm -f "$WORK/in/big.bin"

echo "--- sender killed, then started again at once"
start_receiver
send "$WORK/big.bin" > /dev/null 2>&1 &
SENDER=$!
wait_for 20 journal_over 5000
pkill -9 -P $SENDER
wait $SENDER 2>/dev/null
BEGIN=$SECONDS
check "second attempt succeeds" send "$WORK/big.bin" 2> "$WORK/send.log"
tr '\r' '\n' < "$WORK/send.log" | grep -v '^File' | sed 's/^/      /'
echo "      took $((SECONDS - BEGIN)) s"
check "identical file" cmp "$WORK/big.bin" "$WORK/in/big.bin"
kill $RECEIVER; wait $RECEIVER 2>/dev/null

# What a sender says when the receiver does not know it.
REFUSED='the other device removed this one'
echo "--- a device that was unpaired"
"$BIN" --identity "$WORK/b" unpair sender
start_receiver
send "$WORK/big.bin" > "$WORK/send.log" 2>&1
check "is refused" grep -q "$REFUSED" "$WORK/send.log"
tail -n 1 "$WORK/send.log" | sed 's/^/      /'
check "nothing was written" test -z "$(ls -A "$WORK/in" | grep -v '^big')"
kill $RECEIVER; wait $RECEIVER 2>/dev/null

echo "--- finding the device without an address"
"$BIN" --identity "$WORK/b" pair --name receiver < /dev/null > /dev/null 2>&1 &
LISTENER=$!
timeout 20 "$BIN" --identity "$WORK/a" send "$0" --to receiver > "$WORK/send.log" 2>&1
# The listener refuses the transfer, which proves that it was found.
if grep -q "$REFUSED" "$WORK/send.log"; then echo "PASS  found by mDNS"
else echo "SKIP  not found by mDNS. Expected where multicast is not available"; fi
kill $LISTENER; wait $LISTENER 2>/dev/null

exit $FAILED
