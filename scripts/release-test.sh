#!/bin/bash
# Tests release.sh, push-tag.sh and release-check.sh with invented builds and stand-ins for gh and
# git. Publishes nothing. Works on a copy, below target/release-test.
set -uo pipefail
cd "$(dirname "$0")/.."
WORK="$PWD/target/release-test"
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
  rm -rf "$WORK/in" "$WORK/files"
  local pair
  for pair in app-linux/sharelink-app-linux.tar.gz app-windows/sharelink-app-windows.zip \
    app-macos/sharelink-app-macos.zip android/sharelink-android.apk \
    linux/sharelink-linux.tar.gz windows/sharelink.exe macos/sharelink-macos.tar.gz; do
    mkdir -p "$WORK/in/sharelink-${pair%/*}"
    echo "$pair" > "$WORK/in/sharelink-$pair"
  done
}

rm -rf "$WORK"
mkdir -p "$WORK/bin" "$WORK/scripts" "$WORK/app" "$WORK/docs" "$WORK/sdk/build-tools/36.0.0"
cp docs/android-signing-cert.txt "$WORK/docs/"
cp scripts/release.sh scripts/push-tag.sh scripts/release-check.sh "$WORK/scripts/"
cp Cargo.toml "$WORK/"
cp app/pubspec.yaml "$WORK/app/"
cd "$WORK" || exit 1
printf '# Changelog\n\n## Unreleased\n\n- Later\n\n## %s (2026-01-01)\n\n- This one\n\n## 0.0.1\n\n- Older\n' "$VERSION" > CHANGELOG.md
printf '#!/bin/bash\nprintf "%%s\\n" "$@" > %q\n' "$WORK/gh-call" > bin/gh
chmod +x bin/gh
export PATH="$WORK/bin:$PATH"

# A stand-in for apksigner, which answers from the file certs. signature-test.sh uses the real one.
export ANDROID_HOME="$WORK/sdk"
printf '#!/bin/bash\ncat %q\n' "$WORK/certs" > sdk/build-tools/36.0.0/apksigner
chmod +x sdk/build-tools/36.0.0/apksigner
CERT=$(grep -v '^#' docs/android-signing-cert.txt)
WRONG_CERT=$(printf '0%.0s' {1..64})
signed() {
  printf 'Signer #1 certificate DN: CN=%s\nSigner #1 certificate SHA-256 digest: %s\n' "$1" "$2" > "$WORK/certs"
}
signed Sharelink "$CERT"

# Forms that neither script may accept. push-tag.sh does not compare with the version.
WRONG=("" v "$VERSION" "V$VERSION" "v${VERSION%.*}" "v$VERSION.0" "v0$VERSION" "v$VERSION-rc.1"
  "v$VERSION-rc1" "v$VERSION-test3" "v$VERSION-beta.1" "v$VERSION-" "v$VERSION+1" "v$VERSION;x"
  "v$VERSION:main" "+v$VERSION" "refs/tags/v$VERSION" " v$VERSION" "v$VERSION " "v$VERSION"$'\n'"x"
  "v*" --all --force)

expect 0 "tag v$VERSION is accepted" bash scripts/release.sh check "v$VERSION"
for tag in "${WRONG[@]}" v9.9.9 "v${VERSION}0"; do
  expect 1 "tag ${tag@Q} is refused" bash scripts/release.sh check "$tag"
done

printf '#!/bin/bash\nprintf "%%s\\n" "$*" > %q\n' "$WORK/git-call" > bin/git
chmod +x bin/git
for tag in "${WRONG[@]}"; do
  expect 1 "${tag@Q} is not pushed" bash scripts/push-tag.sh "$tag"
done
expect 1 "two tags are not pushed" bash scripts/push-tag.sh v0.1.1 v0.1.2
expect 1 "and git was never called" test -e git-call
expect 0 "a right tag is pushed" bash scripts/push-tag.sh "v$VERSION"
expect 0 "and only that" grep -qx "push origin refs/tags/v$VERSION" git-call
rm bin/git

expect 0 "the notes are the version's own section" test "$(bash scripts/release.sh notes "v$VERSION" | grep .)" = "- This one"
expect 1 "a version without a section is refused" bash scripts/release.sh notes v9.9.9

builds
expect 0 "all builds are packed" bash scripts/release.sh pack in files
expect 0 "the checksums are right" bash -c "cd files && sha256sum -c SHA256SUMS"
expect 1 "and nothing is published by that" test -e gh-call
expect 0 "the files are published" bash scripts/release.sh publish "v$VERSION" files
expect 1 "not as a draft or a pre-release" grep -qE -- "--(draft|prerelease)" gh-call
expect 0 "only for a tag that exists" grep -qx -- --verify-tag gh-call
expect 0 "with generated notes" grep -qx -- --generate-notes gh-call
expect 0 "and the changelog" grep -qx -- "- This one" target/release-notes.md
expect 0 "first the button for Android" bash -c "head -n 3 target/release-notes.md | grep -q 'latest/download/sharelink-android.apk.*v$VERSION/docs/images/download-android.png.*qr-android.png'"
order() { grep -nE '^(curl |irm |\*\*Installed already|- This one|\| System )' target/release-notes.md | sed 's/^[0-9]*://' | cut -c1-5 | tr '\n' ' '; }
expect 0 "then the commands, what is new and the files" test "$(order)" = "curl  irm h **Ins - Thi | Sys "
expect 1 "without anything of the shell left in it" grep -nE '\\`|\$(images|newest|tag|text)' target/release-notes.md
expect 0 "with 7 builds and the checksums" test "$(grep -c "^files/" gh-call)" = 8

rm gh-call
expect 0 "the release key is accepted" bash scripts/release.sh signature files/sharelink-android.apk
signed Sharelink "$WRONG_CERT"
expect 1 "a wrong fingerprint is refused" bash scripts/release.sh signature files/sharelink-android.apk
expect 1 "and not published" bash scripts/release.sh publish "v$VERSION" files
signed "Android Debug" "$CERT"
expect 1 "a debug key is not published" bash scripts/release.sh publish "v$VERSION" files
signed Sharelink "$CERT"
printf 'Signer #2 certificate SHA-256 digest: %s\n' "$WRONG_CERT" >> certs
expect 1 "nor a second key next to the right one" bash scripts/release.sh publish "v$VERSION" files
: > certs
expect 1 "nor an APK without a certificate" bash scripts/release.sh publish "v$VERSION" files
rm certs
expect 1 "nor one that apksigner refuses" bash scripts/release.sh publish "v$VERSION" files
signed Sharelink "$CERT"
expect 1 "nor anything without apksigner" env ANDROID_HOME=nowhere bash scripts/release.sh publish "v$VERSION" files
echo "# nothing" > docs/android-signing-cert.txt
expect 1 "nor without an expected fingerprint" bash scripts/release.sh publish "v$VERSION" files
echo "$CERT" > docs/android-signing-cert.txt
expect 1 "a wrong tag is not published" bash scripts/release.sh publish v9.9.9 files
echo x >> files/sharelink.exe
expect 1 "a changed file is not published" bash scripts/release.sh publish "v$VERSION" files
builds
bash scripts/release.sh pack in files > log 2>&1
echo x > files/extra
expect 1 "nor an unexpected one" bash scripts/release.sh publish "v$VERSION" files
rm files/extra files/sharelink.exe
expect 1 "nor an incomplete set" bash scripts/release.sh publish "v$VERSION" files
builds
rm in/sharelink-android/sharelink-android.apk
expect 1 "a missing build stops the packing" bash scripts/release.sh pack in files
expect 1 "and gh was never called" test -e gh-call

# For release-check.sh: gh answers from files, and "downloads" the folder web.
cat > bin/gh << 'EOF'
#!/bin/bash
case "$*" in
  "api repos/"*"/releases?per_page=1 "*) cat newest ;;
  "api repos/"*"/releases/latest "*) cat latest ;;
  "release download "*) cp web/* target/release-check/ ;;
  *) echo "$*" >> gh-other; exit 1 ;;
esac
EOF
builds
bash scripts/release.sh pack in web > log 2>&1
printf 'v0.1.1\tfalse\tfalse\t2026-01-01T00:00:00Z\n' > newest
echo v0.1.1 > latest
expect 0 "release-check accepts a good release" bash scripts/release-check.sh
expect 0 "and shows its tag" bash -c "bash scripts/release-check.sh | grep -x 'Newest release: v0.1.1'"
signed Sharelink "$WRONG_CERT"
expect 1 "release-check refuses a wrong fingerprint" bash scripts/release-check.sh
signed "Android Debug" "$CERT"
expect 1 "and a debug key" bash scripts/release-check.sh
rm certs
expect 1 "and an APK that apksigner refuses" bash scripts/release-check.sh
signed Sharelink "$CERT"
expect 1 "and does not pass without apksigner" env ANDROID_HOME=nowhere bash scripts/release-check.sh
echo "# nothing" > docs/android-signing-cert.txt
expect 1 "nor without an expected fingerprint" bash scripts/release-check.sh
echo "$CERT" > docs/android-signing-cert.txt
printf 'v0.1.2\ttrue\ttrue\tnever\n' > newest
rm latest
expect 0 "it reads a draft" bash scripts/release-check.sh
expect 0 "and says so" bash -c "bash scripts/release-check.sh | grep -x 'Draft: true'"
expect 0 "and that it is a pre-release" bash -c "bash scripts/release-check.sh | grep -x 'Pre-release: true'"
expect 1 "it takes no arguments" bash scripts/release-check.sh v0.1.1
echo x > web/extra
expect 1 "a file that is not listed fails" bash scripts/release-check.sh
rm web/extra
echo x >> web/sharelink.exe
expect 1 "a changed file fails" bash scripts/release-check.sh
rm web/SHA256SUMS
expect 1 "a missing list fails" bash scripts/release-check.sh
: > newest
expect 1 "no release at all fails" bash scripts/release-check.sh
expect 1 "it asked gh for nothing else" test -e gh-other
exit $FAILED
