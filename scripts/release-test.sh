#!/bin/bash
# Tests release.sh with invented builds and a stand-in for gh. Publishes nothing.
set -uo pipefail
cd "$(dirname "$0")/.."
WORK=target/release-test
FAILED=0
VERSION=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)

expect() {
  local want=$1 what=$2 got=0
  shift 2
  "$@" > "$WORK/log" 2>&1 || got=1
  if [ "$got" = "$want" ]; then echo "PASS  $what"; else
    echo "FAIL  $what"
    cat "$WORK/log"
    FAILED=1
  fi
}

builds() {
  rm -rf "$WORK/in"
  local pair
  for pair in app-linux/sharelink-app-linux.tar.gz app-windows/sharelink-app-windows.zip \
    app-macos/sharelink-app-macos.zip android/sharelink-android.apk \
    linux/sharelink-linux.tar.gz windows/sharelink.exe macos/sharelink-macos.tar.gz; do
    mkdir -p "$WORK/in/sharelink-${pair%/*}"
    echo "$pair" > "$WORK/in/sharelink-$pair"
  done
}

rm -rf "$WORK"
mkdir -p "$WORK/bin"
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > %q\n' "$PWD/$WORK/gh-call" > "$WORK/bin/gh"
chmod +x "$WORK/bin/gh"
export PATH="$PWD/$WORK/bin:$PATH"

# Forms that neither script may accept. push-tag.sh does not compare with the version.
WRONG=("" v "$VERSION" "V$VERSION" "v${VERSION%.*}" "v$VERSION.0" "v0$VERSION" "v$VERSION-rc.1"
  "v$VERSION-rc1" "v$VERSION-test3" "v$VERSION-beta.1" "v$VERSION-" "v$VERSION+1" "v$VERSION;x"
  "v$VERSION:main" "+v$VERSION" "refs/tags/v$VERSION" " v$VERSION" "v$VERSION " "v$VERSION"$'\n'"x"
  "v*" --all --force)

expect 0 "tag v$VERSION is accepted" bash scripts/release.sh check "v$VERSION"
for tag in "${WRONG[@]}" v9.9.9 "v${VERSION}0"; do
  expect 1 "tag ${tag@Q} is refused" bash scripts/release.sh check "$tag"
done

printf '#!/bin/bash\nprintf "%%s\\n" "$*" > %q\n' "$PWD/$WORK/git-call" > "$WORK/bin/git"
chmod +x "$WORK/bin/git"
for tag in "${WRONG[@]}"; do
  expect 1 "${tag@Q} is not pushed" bash scripts/push-tag.sh "$tag"
done
expect 1 "two tags are not pushed" bash scripts/push-tag.sh v0.1.1 v0.1.2
expect 1 "and git was never called" test -e "$WORK/git-call"
expect 0 "a right tag is pushed" bash scripts/push-tag.sh "v$VERSION"
expect 0 "and only that" grep -qx "push origin refs/tags/v$VERSION" "$WORK/git-call"
rm "$WORK/bin/git"

builds
expect 0 "all builds are published" bash scripts/release.sh publish "v$VERSION" "$WORK/in"
expect 0 "as a pre-release" grep -qx -- --prerelease "$WORK/gh-call"
expect 1 "not as a draft or as the latest" grep -qE -- "--(draft|latest)" "$WORK/gh-call"
expect 0 "with 7 builds and the checksums" test "$(grep -c "/files/" "$WORK/gh-call")" = 8
expect 0 "the checksums are right" bash -c "cd $WORK/in/files && sha256sum -c SHA256SUMS"

rm "$WORK/gh-call"
builds
rm "$WORK/in/sharelink-android/sharelink-android.apk"
expect 1 "a missing build stops it" bash scripts/release.sh publish "v$VERSION" "$WORK/in"
expect 1 "and nothing is published" test -e "$WORK/gh-call"
exit $FAILED
