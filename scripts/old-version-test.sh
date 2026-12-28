#!/usr/bin/env bash
# Sends files between this version and an older one, as two processes on this
# machine, in both directions, also after the receiver was stopped halfway.
# Both must be built: target/release/sharelink, and the older one, whose path is
# the argument. scripts/old-version-build.sh builds 0.1.5.
# Usage, from the project folder: bash scripts/old-version-test.sh [old program]
# Every check runs, even if an earlier one fails.
set -u
NEW="$PWD/target/release/sharelink"
OLD="${1:-$PWD/target/old-build/release/sharelink}"
WORK="$(mktemp -d)"
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$WORK"' EXIT
FAILED=0

check() { # check <name> <command...>
  local name="$1"; shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; FAILED=1; fi
}

wait_for() { # wait_for <seconds> <command...>, polling every 10 ms
  local end=$((SECONDS + $1)); shift
  until "$@"; do [ $SECONDS -lt $end ] || return 1; sleep 0.01; done
}

listening() { grep -q 'Listening on 0.0.0.0' "$WORK/receive.log"; }
port() { sed -n 's/.*0\.0\.0\.0://p' "$1" | head -1; }
link_shown() { grep -q '^sharelink://' "$WORK/pair.log"; }
journal_size() { stat -c %s "$WORK/in"/.sharelink-*.journal 2>/dev/null || echo 0; }
journal_over() { [ "$(journal_size)" -gt "$1" ]; }

receive() { # receive <program>
  : > "$WORK/receive.log"
  "$1" --identity "$WORK/b" receive "$WORK/in" --yes --once > "$WORK/receive.log" 2>&1 &
  RECEIVER=$!
  wait_for 10 listening || cat "$WORK/receive.log"
}

send() { # send <program>
  timeout 60 "$1" --identity "$WORK/a" send "$WORK/big.bin" --to receiver \
    --addr "127.0.0.1:$(port "$WORK/receive.log")" > "$WORK/send.log" 2>&1
}

ended() { ! kill -0 "$RECEIVER" 2>/dev/null; }
finish() { # A receiver that got nothing would wait forever.
  wait_for 5 ended || kill "$RECEIVER" 2>/dev/null
  wait "$RECEIVER" 2>/dev/null
}

direction() { # direction <name> <sending program> <receiving program>
  echo "--- $1"
  rm -rf "$WORK/a" "$WORK/b" "$WORK/in"
  mkdir "$WORK/in"
  : > "$WORK/pair.log"
  echo y | timeout 60 "$3" --identity "$WORK/b" pair --name receiver > "$WORK/pair.log" 2>&1 &
  local pairing=$!
  wait_for 10 link_shown
  timeout 60 "$2" --identity "$WORK/a" pair "$(grep '^sharelink://' "$WORK/pair.log")" \
    --name sender --addr "127.0.0.1:$(port "$WORK/pair.log")" > "$WORK/join.log" 2>&1
  check "they can pair" test $? = 0
  wait $pairing

  receive "$3"
  send "$2"
  check "a file arrives" test $? = 0
  finish
  tr '\r' '\n' < "$WORK/send.log" | grep '^Sent' | sed 's/^/      /'
  check "it is the same" cmp "$WORK/big.bin" "$WORK/in/big.bin"
  rm -f "$WORK/in/big.bin"

  receive "$3"
  send "$2" &
  local sending=$!
  # Of about 45 kB for the whole file.
  wait_for 20 journal_over 9000
  kill -9 $RECEIVER 2>/dev/null
  pkill -9 -P $sending 2>/dev/null
  wait $RECEIVER $sending 2>/dev/null
  check "it was stopped halfway" test ! -e "$WORK/in/big.bin" -a "$(journal_size)" -gt 9000
  receive "$3"
  send "$2"
  check "it continues" test $? = 0
  finish
  check "it is the same" cmp "$WORK/big.bin" "$WORK/in/big.bin"
  tr '\r' '\n' < "$WORK/send.log" | grep -iE 'protocol|unknown|failed' | sed 's/^/      /'
}

# Both name the commit that is checked out here, also the one built from the tag.
echo "new: $("$NEW" --version), old: $("$OLD" --version)"
check "they are two different programs" test "$(sha256sum < "$NEW")" != "$(sha256sum < "$OLD")"
head -c 1G /dev/urandom > "$WORK/big.bin"
direction "this version sends to the old one" "$NEW" "$OLD"
direction "the old version sends to this one" "$OLD" "$NEW"
exit $FAILED
