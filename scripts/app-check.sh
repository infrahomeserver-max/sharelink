#!/usr/bin/env bash
# Regenerate the bridge, then analyze and test the Flutter app.
# Usage, from the project folder: bash scripts/app-check.sh
# Full output is in target/logs/app/.
set -u
. scripts/env.sh
LOGS="$SHARELINK_ROOT/target/logs/app"
mkdir -p "$LOGS"
FAILED=0

step() { # step <name> <command...>, run from app/
  local name="$1"; shift
  if (cd app && "$@") > "$LOGS/$name.log" 2>&1; then
    echo "PASS  $name"
  else
    echo "FAIL  $name, see $LOGS/$name.log"
    tail -n 60 "$LOGS/$name.log"
    return 1
  fi
}

# These change files, so they run one after another.
step codegen flutter_rust_bridge_codegen generate || FAILED=1
step format cargo fmt --all || FAILED=1
# The same files as CI. The generated ones under lib/src are left alone.
step dart-format bash -c 'dart format lib/*.dart test hook' || FAILED=1

# These only read them.
step analyze flutter analyze & ANALYZE=$!
step test flutter test & TEST=$!
for job in $ANALYZE $TEST; do
  wait "$job" || FAILED=1
done
exit $FAILED
