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

for tag in "v$VERSION" "v$VERSION-rc.1" "v$VERSION-rc.10"; do
  expect 0 "tag $tag is accepted" bash scripts/release.sh check "$tag"
done
for tag in "" "$VERSION" "$VERSION-rc.1" v9.9.9 v9.9.9-rc.1 "v${VERSION%.*}" "v$VERSION.0" \
  "v0$VERSION" "v$VERSION-rc" "v$VERSION-rc1" "v$VERSION-rc." "v$VERSION-rc.01" \
  "v$VERSION-rc.1.2" "v$VERSION-RC.1" "v$VERSION-test3" "v$VERSION-beta.1" "v$VERSION+1" \
  "v$VERSION-rc.1+1" "v$VERSION-rc.1;x" "v$VERSION-rc.1:main" " v$VERSION" "v$VERSION "; do
  expect 1 "tag $tag is refused" bash scripts/release.sh check "$tag"
done

builds
expect 0 "all builds are published" bash scripts/release.sh publish "v$VERSION-rc.1" "$WORK/in"
expect 0 "as a pre-release" grep -qx -- --prerelease "$WORK/gh-call"
expect 0 "that says it is a test version" grep -q "Test version" "$WORK/in/notes.md"
expect 0 "with 7 builds and the checksums" test "$(grep -c "/files/" "$WORK/gh-call")" = 8
expect 0 "the checksums are right" bash -c "cd $WORK/in/files && sha256sum -c SHA256SUMS"

builds
expect 0 "a real version is prepared" bash scripts/release.sh publish "v$VERSION" "$WORK/in"
expect 0 "as a draft for the owner" grep -qx -- --draft "$WORK/gh-call"
expect 1 "and not as a pre-release" grep -qx -- --prerelease "$WORK/gh-call"
expect 1 "or a test version" grep -q "Test version" "$WORK/in/notes.md"

rm "$WORK/gh-call"
builds
rm "$WORK/in/sharelink-android/sharelink-android.apk"
expect 1 "a missing build stops it" bash scripts/release.sh publish "v$VERSION-rc.1" "$WORK/in"
expect 1 "and nothing is published" test -e "$WORK/gh-call"
exit $FAILED
