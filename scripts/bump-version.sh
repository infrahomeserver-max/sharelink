#!/bin/bash
# Sets the version of the next release in Cargo.toml, Cargo.lock, app/pubspec.yaml and CHANGELOG.md.
# Commits nothing and needs no network. Usage: bash scripts/bump-version.sh 0.1.2
# It takes only the next patch number, or the next minor one with patch 0. A version that
# CHANGELOG.md does not list yet was never released, so then it takes only that one.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=target/bump-version

fail() { echo "FAIL  $1, nothing was changed" >&2; exit 1; }

if [ $# -ne 1 ]; then echo "Usage: bump-version.sh X.Y.Z" >&2; exit 2; fi
new=$1
core=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)
app=$(sed -n 's/^version: \(.*\)+[0-9]*$/\1/p' app/pubspec.yaml)
build=$(sed -n 's/^version: .*+\([0-9]*\)$/\1/p' app/pubspec.yaml)
n='(0|[1-9][0-9]*)'
[[ "$core" =~ ^$n\.$n\.$n$ ]] || fail "Cargo.toml has no plain version"
major=${BASH_REMATCH[1]} minor=${BASH_REMATCH[2]} patch=${BASH_REMATCH[3]}
[ "$core" = "$app" ] || fail "Cargo.toml has version $core, but app/pubspec.yaml has $app"
[[ "$build" =~ ^[1-9][0-9]*$ ]] || fail "app/pubspec.yaml has no build number"

# section <name>: what CHANGELOG.md has below that heading. listed <name>: whether it is there.
section() { awk -v name="$1" '/^## / { on = ($2 == name); next } on' CHANGELOG.md; }
listed() { awk -v name="$1" '/^## / && $2 == name { found = 1 } END { exit !found }' CHANGELOG.md; }

if listed "$core"; then
  want=$major.$minor.$((patch + 1)) larger=$major.$((minor + 1)).0
  [ "$new" = "$want" ] || [ "$new" = "$larger" ] || fail "the next version is $want or $larger, not $new"
else
  [ "$new" = "$core" ] || fail "the next version is $core, not $new"
fi
grep -q '[^[:space:]]' <<< "$(section Unreleased)" || fail "CHANGELOG.md has nothing under Unreleased"

# Everything is written elsewhere first, so that an error leaves the project as it was.
rm -rf "$OUT"
mkdir -p "$OUT"
sed "s/^version = \".*\"\$/version = \"$new\"/" Cargo.toml > "$OUT/Cargo.toml"
sed "s/^version: .*\$/version: $new+$((build + 1))/" app/pubspec.yaml > "$OUT/pubspec.yaml"
# Only our own packages, whose names start with sharelink-.
awk -v new="$new" '
  /^name = / { own = /^name = "sharelink-/ }
  own && /^version = / { $0 = "version = \"" new "\""; own = 0 }
  { print }' Cargo.lock > "$OUT/Cargo.lock"
awk -v heading="## $new ($(date +%F))" '
  { print }
  $0 == "## Unreleased" { print ""; print heading }' CHANGELOG.md > "$OUT/CHANGELOG.md"

# Without -p, cp keeps the permissions of the file it replaces.
cp "$OUT/Cargo.toml" Cargo.toml
cp "$OUT/Cargo.lock" Cargo.lock
cp "$OUT/pubspec.yaml" app/pubspec.yaml
cp "$OUT/CHANGELOG.md" CHANGELOG.md
echo "Version $new, build $((build + 1)). Now read the diff, test, and commit these four files as \"Release $new\":"
echo "Cargo.toml Cargo.lock app/pubspec.yaml CHANGELOG.md"
