#!/bin/bash
# Proves with the real apksigner that "release.sh signature" refuses an APK with a wrong key, a debug
# key or a broken signature. Signs copies of an APK with keys made here and thrown away again.
# Needs ANDROID_HOME and Java. Usage: signature-test.sh <apk>
set -uo pipefail
APK=$(realpath "$1")
cd "$(dirname "$0")/.."
WORK=target/signature-test
FAILED=0
TOOL=$(find "$ANDROID_HOME/build-tools" -mindepth 2 -maxdepth 2 -name apksigner | sort -V | tail -n 1)
rm -rf "$WORK"
mkdir -p "$WORK"

# Makes a key with this name in its certificate, and signs a copy of the APK with it.
sign() {
  keytool -genkeypair -keystore "$WORK/$1.p12" -storetype PKCS12 -storepass throwaway -alias test \
    -keyalg RSA -keysize 2048 -validity 1 -dname "$2" 2> /dev/null &&
    "$TOOL" sign --ks "$WORK/$1.p12" --ks-pass pass:throwaway --out "$WORK/$1.apk" "$APK" &&
    "$TOOL" verify "$WORK/$1.apk"
}

# The check must fail, and for the right reason.
refused() {
  if bash scripts/release.sh signature "$2" > "$WORK/log" 2>&1; then
    echo "FAIL  $1 is accepted"
    FAILED=1
  elif ! grep -q "^FAIL  $3" "$WORK/log"; then
    echo "FAIL  $1 is refused for another reason:"
    cat "$WORK/log"
    FAILED=1
  else
    echo "PASS  $1 is refused"
  fi
}

if ! sign other "CN=Sharelink" || ! sign debug "CN=Android Debug, O=Android, C=US"; then
  echo "FAIL  could not sign the copies"
  exit 1
fi
cp "$APK" "$WORK/broken.apk"
echo x >> "$WORK/broken.apk"

refused "another key with the same name" "$WORK/other.apk" "the APK is signed with another key"
refused "a debug key" "$WORK/debug.apk" "the APK is signed with a debug key"
refused "a changed APK" "$WORK/broken.apk" "the APK has no valid signature"
rm -rf "$WORK"
exit $FAILED
