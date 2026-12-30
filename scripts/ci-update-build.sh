#!/bin/bash
# Prepares the source for a build with an invented version, which gets its updates from a test
# server on the same machine. Only for the update tests in CI, since it changes files that belong to
# the project. A release can never come from here: build-version.sh check refuses such a build.
# Usage: ci-update-build.sh <version>
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${GITHUB_ACTIONS:-}" != true ] || [ "${GITHUB_REF_TYPE:-}" = tag ]; then
  echo "FAIL  this is only for GitHub's machines, and never for a tag" >&2
  exit 2
fi
new=$1
[[ "$new" =~ ^9\.9\.([0-9])$ ]] || { echo "FAIL  the version must be 9.9.X" >&2; exit 2; }

change() { # change <file> <command that reads it>
  local file=$1; shift
  "$@" "$file" > "$file.new"
  mv "$file.new" "$file"
}
change Cargo.toml sed "s/^version = \".*\"\$/version = \"$new\"/"
change app/pubspec.yaml sed "s/^version: .*\$/version: $new+99${BASH_REMATCH[1]}/"
change Cargo.lock awk -v new="$new" '
  /^name = / { own = /^name = "sharelink-/ }
  own && /^version = / { $0 = "version = \"" new "\""; own = 0 }
  { print }'
printf '%s\t%s\n' "$new" "$(git rev-parse --short=7 HEAD)" > build-version
echo "http://127.0.0.1:29499/sharelink-test-server" > test-server
# So that nothing takes an earlier build of these for the current one.
for file in crates/sharelink-core/build.rs crates/sharelink-net/build.rs crates/sharelink-bridge/src/lib.rs; do
  echo "// Test build $new" >> "$file"
done
echo "The source is now $new, for tests only"
