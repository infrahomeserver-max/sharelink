#!/usr/bin/env bash
# Tests scripts/ci-retry.sh, and that CI uses it only for downloads of tools.
# Usage, from the project folder: bash scripts/ci-retry-test.sh
set -euo pipefail
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export CI_RETRY_WAITS="0 0"

# Fails as often as told, with exit code 7, and counts how often it was started.
cat > "$WORK/flaky" << 'END'
#!/usr/bin/env bash
count=$(($(cat "$1" 2> /dev/null || echo 0) + 1))
echo "$count" > "$1"
[ "$count" -gt "$2" ] || exit 7
END

check() { # check <name> <failures> <expected exit code> <expected number of starts>
  local code=0 starts
  bash scripts/ci-retry.sh bash "$WORK/flaky" "$WORK/$2" "$2" 2> "$WORK/log" || code=$?
  starts=$(cat "$WORK/$2")
  if [ "$code" = "$3" ] && [ "$starts" = "$4" ]; then echo "PASS  $1"; return; fi
  echo "FAIL  $1: exit code $code after $starts starts"
  exit 1
}
check "a command that works runs once" 0 0 1
check "one refusal is got over" 1 0 2
check "two as well" 2 0 3
check "but not three, and the exit code stays" 3 7 3

# "FAIL  " would make scripts/ci-verdict.sh take a refused download for a failure of ours.
if grep -q 'FAIL  ' "$WORK/log"; then echo "FAIL  it sounds like a failed check"; exit 1; fi
echo "PASS  it does not sound like a failed check"

ALLOWED='rustup toolchain install |cargo install cargo-deny |flutter pub get |sudo apt-get (update|install) |bash \.\./scripts/ci-android-tools\.sh$'
ALLOWED+='|git clone |"\$FLUTTER/bin/flutter" --disable-analytics$|"\$TOOLS/sdkmanager" '
uses=$(grep -rhoE 'ci-retry\.sh"? .*' .github scripts/ci-flutter.sh scripts/ci-android-tools.sh scripts/android-smoke.sh \
  | sed -E 's/^ci-retry\.sh"? //')
others=$(grep -vE "^($ALLOWED)" <<< "$uses" || true)
if [ -n "$others" ]; then echo "FAIL  used for something else than a download: $others"; exit 1; fi
echo "PASS  CI uses it only for downloads, in $(wc -l <<< "$uses") places"
