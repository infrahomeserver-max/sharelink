#!/usr/bin/env bash
# The Linux steps of CI that scripts/check.sh and scripts/app-check.sh do not
# cover. Every step runs, even if an earlier one fails. Full output is in
# target/logs/ci-linux/. Usage, from the project folder: bash scripts/ci-linux.sh
set -u
. scripts/env.sh
LOGS="$SHARELINK_ROOT/target/logs/ci-linux"
mkdir -p "$LOGS"
FAILED=0

step() { # step <name> <command...>
  local name="$1"; shift
  if "$@" > "$LOGS/$name.log" 2>&1; then
    echo "PASS  $name"
  else
    echo "FAIL  $name, see $LOGS/$name.log"
    tail -n 40 "$LOGS/$name.log"
    FAILED=1
  fi
}

step release-test bash scripts/release-test.sh
step bump-version-test bash scripts/bump-version-test.sh
step deny cargo deny --locked check
step license-test bash scripts/license-test.sh
step build-cli cargo build --release --locked -p sharelink-cli
# CI also runs this on a 64 MB tmpfs, which needs root here.
step disk-full bash scripts/disk-full.sh
step dart-format bash -c 'cd app && dart format --output=none --set-exit-if-changed lib/*.dart test hook'
step flutter-build-linux bash -c 'cd app && flutter build linux --release --no-pub --split-debug-info=build/symbols'
exit $FAILED
