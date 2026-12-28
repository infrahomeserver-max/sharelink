#!/usr/bin/env bash
# Tests scripts/ci-cache-trim.sh in a new, empty folder. Never touches the project's own builds.
# Usage, from the project folder: bash scripts/ci-cache-trim-test.sh
set -euo pipefail
TRIM="$PWD/scripts/ci-cache-trim.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
export HOME="$WORK/home"
HOOK=app/.dart_tool/hooks_runner/shared/sharelink_app/build/abc/target
WINDOWS=home/AppData/Local/Temp/frb_native_assets_123/abc/target

for build in target/debug target/release "$HOOK/release" "$HOOK/x86_64-linux-android/release" "$WINDOWS/release"; do
  mkdir -p "$build/build/ring/1" "$build/build/sharelink-net/1" "$build/incremental/x" "$build/examples"
  touch "$build/build/ring/1/lib" "$build/build/sharelink-net/1/lib" "$build/sharelink" "$build/libsharelink_bridge.so"
done
mkdir -p target/logs target/size/sharelink-old
touch target/logs/sharelink.txt target/size/sharelink-old/file

check() { # check <what it proves> <command...>
  local name=$1; shift
  if "$@"; then echo "PASS  $name"; else echo "FAIL  $name"; exit 1; fi
}
refused() { ! "$@" > /dev/null; }
count() { [ "$(find . -type f | wc -l)" = "$1" ]; }

check "refused outside CI" refused env -u GITHUB_ACTIONS bash "$TRIM"
mkdir .toolchain
check "refused where somebody works" refused env GITHUB_ACTIONS=true bash "$TRIM"
check "and nothing was deleted" count 22
rmdir .toolchain
check "runs in CI" env GITHUB_ACTIONS=true bash "$TRIM"
check "libraries stay" test "$(find . -path '*/build/ring/1/lib' | wc -l)" = 5
check "other files in target stay" test -f target/logs/sharelink.txt -a -f target/size/sharelink-old/file
check "our own builds are gone" count 7
