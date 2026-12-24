#!/usr/bin/env bash
# Builds the command-line tool as CI would for a tag, and checks what it says about itself.
# Usage, from the project folder: bash scripts/build-version-test.sh
# Run nothing else meanwhile: other builds would get the invented version too.
set -u
. scripts/env.sh
LOG=target/logs/build-version-test.log
mkdir -p target/logs
FAILED=0
if [ -e build-version ]; then echo "FAIL  there is already a build-version"; exit 1; fi
trap 'rm -f build-version' EXIT

says() { # says <what> <expected text>
  local got
  cargo build --locked -p sharelink-cli > "$LOG" 2>&1 || { tail -n 30 "$LOG"; FAILED=1; return; }
  got=$(target/debug/sharelink --version)
  if [ "$got" = "sharelink $2" ]; then echo "PASS  $1: $got"; else echo "FAIL  $1: $got, not $2"; FAILED=1; fi
}

core=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)
commit=$(git rev-parse --short=7 HEAD)

export GITHUB_REF_TYPE=tag
export GITHUB_REF_NAME="v$core"
bash scripts/build-version.sh > "$LOG" || { cat "$LOG"; FAILED=1; }
says "a build for v$core" "$core (build $commit)"
bash scripts/build-version.sh check target/debug/sharelink || FAILED=1

for tag in v9.9.9 "v$core-rc.1"; do
  export GITHUB_REF_NAME="$tag"
  if bash scripts/build-version.sh > "$LOG"; then echo "FAIL  tag $tag is refused"; FAILED=1; else echo "PASS  tag $tag is refused"; fi
done
printf '9.9.9\t1234567\n' > build-version
if bash scripts/build-version.sh check target/debug/sharelink > "$LOG"; then
  echo "FAIL  a build without its version is refused"; FAILED=1
else
  echo "PASS  a build without its version is refused"
fi
if cargo build --locked -p sharelink-cli > "$LOG" 2>&1; then
  echo "FAIL  a version that does not fit stops the build"; FAILED=1
else
  echo "PASS  a version that does not fit stops the build"
fi

rm build-version
unset GITHUB_REF_TYPE GITHUB_REF_NAME
says "a build without a tag" "$core-dev (build $commit)"
exit $FAILED
