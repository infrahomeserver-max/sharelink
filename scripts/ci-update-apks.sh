#!/bin/bash
# Builds what "android-smoke.sh update" needs: version 9.9.8 that gets its updates from a test
# server, version 9.9.9, and a copy of that with another key, which is made here and thrown away.
# Made for GitHub's Linux machines. Usage, from the project folder: ci-update-apks.sh <new folder>
set -euo pipefail
OUT=$1
TOOL=$(find "$ANDROID_HOME/build-tools" -mindepth 2 -maxdepth 2 -name apksigner | sort -V | tail -n 1)
mkdir "$OUT"

build() { # build <version> <file>
  bash scripts/ci-update-build.sh "$1"
  (cd app && flutter build apk --release --no-pub --target-platform android-x64 --split-debug-info=build/symbols)
  mv app/build/app/outputs/flutter-apk/app-release.apk "$OUT/$2"
  unzip -qo "$OUT/$2" 'lib/*' -d "$OUT/parts"
  if ! LC_ALL=C grep -raqF "$1 (build " "$OUT/parts/lib"; then echo "FAIL  the build is not $1"; exit 1; fi
  if bash scripts/build-version.sh check "$OUT/parts/lib"; then
    echo "FAIL  a build with a test server passes the check for a release"
    exit 1
  fi
  rm -r "$OUT/parts"
}
build 9.9.8 old.apk
build 9.9.9 new.apk
keytool -genkeypair -keystore "$OUT/other.p12" -storetype PKCS12 -storepass throwaway -alias test \
  -keyalg RSA -keysize 2048 -validity 1 -dname "CN=Sharelink" 2> /dev/null
"$TOOL" sign --ks "$OUT/other.p12" --ks-pass pass:throwaway --out "$OUT/other.apk" "$OUT/new.apk"
rm "$OUT/other.p12"
ls -l "$OUT"
