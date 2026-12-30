#!/bin/bash
# Tests bump-version.sh on a copy below target/bump-version-test. Needs no network.
# Usage: bash scripts/bump-version-test.sh
set -uo pipefail
cd "$(dirname "$0")/.."
WORK="$PWD/target/bump-version-test"
FAILED=0
rm -rf "$WORK" "$WORK.before"
mkdir -p "$WORK/scripts" "$WORK/app"
cp scripts/bump-version.sh scripts/release.sh "$WORK/scripts/"
cp Cargo.toml Cargo.lock "$WORK/"
cp app/pubspec.yaml "$WORK/app/"
cp -r "$WORK" "$WORK.before"
cd "$WORK" || exit 1
trap 'rm -rf "$WORK.before"' EXIT

expect() { # expect <0 or 1> <what> <command...>
  local want=$1 what=$2 got=0
  shift 2
  "$@" > "$WORK/log" 2>&1 || got=1
  if [ "$got" = "$want" ]; then echo "PASS  $what"; else
    echo "FAIL  $what"
    cat "$WORK/log"
    FAILED=1
  fi
}
bump() { bash scripts/bump-version.sh "$@"; }
says() { grep -qxF -- "$2" "$1"; }
state() { sha256sum Cargo.toml Cargo.lock app/pubspec.yaml CHANGELOG.md; }
own() { grep -A 1 '^name = "sharelink-' "$1" | grep -c "^version = \"$2\"\$"; }
others() { awk '/^name = / { own = /^name = "sharelink-/ } !(own && /^version = /)' "$1"; }

core=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)
build=$(sed -n 's/^version: .*+\([0-9]*\)$/\1/p' app/pubspec.yaml)
next=${core%.*}.$((${core##*.} + 1))
after=${core%.*}.$((${core##*.} + 2))
major=${core%%.*} minor=${core#*.}
minor=${minor%%.*}
larger=$major.$((minor + 1)).0
packages=$(grep -c '^name = "sharelink-' Cargo.lock)

printf '# Changelog\n\n## Unreleased\n\n- One\n' > CHANGELOG.md
expect 1 "a version that was never released is not skipped" bump "$next"
expect 1 "not even by the next minor version" bump "$larger"
expect 0 "and is accepted itself" bump "$core"
expect 0 "it gets its own section" bash -c "[ \"\$(bash scripts/release.sh notes v$core | xargs)\" = '- One' ]"
expect 1 "nothing new to release is refused" bump "$next"

printf '# Changelog\n\n## Unreleased\n\n- Two\n\n## %s (2026-01-01)\n\n- One\n' "$core" > CHANGELOG.md
before=$(state)
for bad in "" "$core" "$after" "v$next" "$next-rc.1" "$next+1" "0$next" "$next.0" "${next%.*}" 99.0.0 "$next;x" "$next " \
  "$major.$((minor + 1)).1" "$major.$((minor + 2)).0" "$major.$((minor + 1))" "$((major + 1)).0.0" "v$larger"; do
  expect 1 "${bad@Q} is refused" bump "$bad"
done
expect 1 "no version is refused" bump
expect 1 "two versions are refused" bump "$next" "$next"
expect 0 "a refusal changes nothing" test "$(state)" = "$before"

expect 0 "the next patch is accepted" bump "$next"
expect 0 "Cargo.toml and the app have it, as the tag check wants" bash scripts/release.sh check "v$next"
expect 0 "the app's build number grows each time" says app/pubspec.yaml "version: $next+$((build + 2))"
expect 0 "all $packages packages in Cargo.lock have it" test "$(own Cargo.lock "$next")" = "$packages"
expect 0 "and nothing else in Cargo.lock changed" test "$(others Cargo.lock)" = "$(others "$WORK.before/Cargo.lock")"
expect 0 "one line changed in Cargo.toml" test "$(diff Cargo.toml "$WORK.before/Cargo.toml" | grep -c '^<')" = 1
expect 0 "the changelog keeps an empty Unreleased and the older version" test \
  "$(cat CHANGELOG.md)" = "$(printf '# Changelog\n\n## Unreleased\n\n## %s (%s)\n\n- Two\n\n## %s (2026-01-01)\n\n- One' "$next" "$(date +%F)" "$core")"

sed "s/^version: .*/version: 9.9.9+1/" "$WORK.before/app/pubspec.yaml" > app/pubspec.yaml
expect 1 "versions that differ are refused" bump "$after"

cp "$WORK.before/Cargo.toml" "$WORK.before/Cargo.lock" .
cp "$WORK.before/app/pubspec.yaml" app/
printf '# Changelog\n\n## Unreleased\n\n- Two\n\n## %s (2026-01-01)\n\n- One\n' "$core" > CHANGELOG.md
expect 0 "the next minor version is accepted" bump "$larger"
expect 0 "Cargo.toml and the app have that one too" bash scripts/release.sh check "v$larger"
expect 0 "and all $packages packages in Cargo.lock" test "$(own Cargo.lock "$larger")" = "$packages"
exit $FAILED
