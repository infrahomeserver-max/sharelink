#!/usr/bin/env bash
# Format, lint and test all Rust code.
# Usage, from the project folder: bash scripts/check.sh
# Every step runs, even if an earlier one fails. Full output is in target/logs/check/.
set -u
. scripts/env.sh
LOGS=target/logs/check
mkdir -p "$LOGS"
FAILED=0

step() { # step <name> <command...>
  local name="$1"; shift
  if "$@" > "$LOGS/$name.log" 2>&1; then
    echo "PASS  $name"
  else
    echo "FAIL  $name, see $LOGS/$name.log"
    tail -n 60 "$LOGS/$name.log"
    FAILED=1
  fi
}

step format cargo fmt --all -- --check
step lint cargo clippy --workspace --all-targets --locked -- -D warnings
step test cargo test --workspace --locked --no-fail-fast
grep '^test result' "$LOGS/test.log" | grep -v ' 0 passed; 0 failed'
exit $FAILED
