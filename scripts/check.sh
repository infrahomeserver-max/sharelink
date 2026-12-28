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
    return 1
  fi
}

# Every test program except the slowest, found by file name so that a new one
# cannot be forgotten.
OTHERS=()
for file in crates/*/tests/*.rs; do
  name="$(basename "$file" .rs)"
  [ "$name" = engine ] || OTHERS+=(--test "$name")
done

step format cargo fmt --all -- --check & FORMAT=$!
step lint cargo clippy --workspace --all-targets --locked -- -D warnings || FAILED=1
wait "$FORMAT" || FAILED=1

# Built once, then run at the same time. Always with --workspace, because
# choosing single packages would build everything again.
TEST=(cargo test --workspace --locked --no-fail-fast)
if step build "${TEST[@]}" --no-run; then
  step test-engine "${TEST[@]}" --test engine & ENGINE=$!
  step test-others "${TEST[@]}" --lib --bins "${OTHERS[@]}" & REST=$!
  step test-docs "${TEST[@]}" --doc & DOCS=$!
  for job in $ENGINE $REST $DOCS; do
    wait "$job" || FAILED=1
  done
  grep -h '^test result' "$LOGS"/test-*.log | grep -v ' 0 passed; 0 failed'
else
  FAILED=1
fi

# Cargo keeps old builds forever.
SIZE="$(du -sm target/debug 2>/dev/null | cut -f 1)"
if [ "${SIZE:-0}" -gt 15000 ]; then
  echo "NOTE  target/debug has $((SIZE / 1000)) GB. To empty it: bash scripts/clean-target.sh"
fi
exit $FAILED
