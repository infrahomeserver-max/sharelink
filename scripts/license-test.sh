#!/usr/bin/env bash
# Checks that a forbidden license fails the dependency check. It uses the rules
# in deny.toml without ISC, a license that some dependencies need.
# Usage, from the project folder, with cargo-deny installed: bash scripts/license-test.sh
set -eu
WORK=target/logs/license-test
mkdir -p "$WORK"
# CI has its own toolchain.
if [ -d .toolchain ]; then . scripts/env.sh; fi

fail() { echo "FAIL  $1"; tail -n 30 "$WORK/log"; exit 1; }

cargo deny --locked --config deny.toml check licenses > "$WORK/log" 2>&1 || fail "the normal rules should pass"
echo "PASS  the normal rules accept all licenses"

grep -v '"ISC"' deny.toml > "$WORK/deny.toml"
! cmp -s deny.toml "$WORK/deny.toml" || fail "ISC is not in deny.toml"
if cargo deny --locked --config "$WORK/deny.toml" check licenses > "$WORK/log" 2>&1; then
  fail "a forbidden license was accepted"
fi
# Any other error, such as a wrong option, must not count.
grep -q 'licenses FAILED' "$WORK/log" || fail "it failed for another reason"
grep -q 'error\[rejected\]' "$WORK/log" || fail "no license was rejected"
echo "PASS  a forbidden license fails the check"
