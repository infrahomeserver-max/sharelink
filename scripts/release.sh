#!/bin/bash
# Checks, packs and publishes a release. CI runs it. The order of a release is in docs/RELEASING.md.
# Usage: release.sh check <tag>              checks that the tag fits the version numbers
#        release.sh notes <tag>              prints what CHANGELOG.md says about that version
#        release.sh pack <builds> <files>    collects the builds, writes and verifies SHA256SUMS
#        release.sh signature <apk>          checks that the APK is signed with the release key
#        release.sh publish <tag> <files>    verifies the files and the signature, and publishes them
set -euo pipefail
cd "$(dirname "$0")/.."

FILES=(
  sharelink-app-linux.tar.gz sharelink-app-windows.zip sharelink-app-macos.zip
  sharelink-android.apk sharelink-linux.tar.gz sharelink.exe sharelink-macos.tar.gz
)

check() {
  local core app
  core=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)
  app=$(sed -n 's/^version: \([^+]*\).*$/\1/p' app/pubspec.yaml)
  if [ "$core" != "$app" ]; then
    echo "FAIL  Cargo.toml has version $core, but app/pubspec.yaml has $app"
    exit 1
  fi
  # Three numbers, without leading zeros or anything after them.
  local n='(0|[1-9][0-9]*)'
  if ! [[ "$1" =~ ^v$n\.$n\.$n$ ]] || [ "$1" != "v$core" ]; then
    echo "FAIL  the tag must be v$core, not $1"
    exit 1
  fi
  echo "PASS  the tag fits version $core"
}

notes() {
  local text
  text=$(awk -v version="${1#v}" '/^## / { on = ($2 == version); next } on' CHANGELOG.md)
  if ! grep -q '[^[:space:]]' <<< "$text"; then
    echo "FAIL  CHANGELOG.md says nothing about $1" >&2
    exit 1
  fi
  echo "$text"
}

pack() {
  local builds=$1 out=$2 file found
  mkdir "$out"
  for file in "${FILES[@]}"; do
    # Each build is in a folder with the name of its artifact.
    found=$(find "$builds" -mindepth 2 -maxdepth 2 -type f -name "$file")
    if [ ! -f "$found" ]; then
      echo "FAIL  expected $file once, found: ${found:-nothing}"
      exit 1
    fi
    cp "$found" "$out/"
  done
  (cd "$out" && sha256sum "${FILES[@]}" > SHA256SUMS)
  verify "$out"
}

# Exactly the expected files, each with the right checksum.
verify() {
  local want got
  want=$(printf '%s\n' "${FILES[@]}" SHA256SUMS | LC_ALL=C sort)
  got=$(find "$1" -mindepth 1 -printf '%P\n' | LC_ALL=C sort)
  if [ "$got" != "$want" ]; then
    echo "FAIL  these are not the expected files:"
    echo "$got"
    exit 1
  fi
  want=$(printf '%s\n' "${FILES[@]}" | LC_ALL=C sort)
  got=$(awk '{ print $2 }' "$1/SHA256SUMS" | LC_ALL=C sort)
  if [ "$got" != "$want" ]; then
    echo "FAIL  SHA256SUMS does not list exactly the files"
    exit 1
  fi
  (cd "$1" && sha256sum --strict -c SHA256SUMS)
}

# The certificate must be the one in docs/android-signing-cert.txt, and the only one.
# release-check.sh does the same on its own, since it runs outside the sandbox.
signature() {
  local want tool certs got
  want=$(grep -v '^#' docs/android-signing-cert.txt || true)
  if ! [[ "$want" =~ ^[0-9a-f]{64}$ ]]; then
    echo "FAIL  docs/android-signing-cert.txt has no valid fingerprint"
    exit 1
  fi
  tool=$(find "${ANDROID_HOME:-/nonexistent}/build-tools" -mindepth 2 -maxdepth 2 -name apksigner 2> /dev/null | sort -V | tail -n 1 || true)
  if [ -z "$tool" ]; then echo "FAIL  no apksigner in ANDROID_HOME"; exit 1; fi
  if ! certs=$("$tool" verify --print-certs "$1" 2>&1); then
    echo "$certs"
    echo "FAIL  the APK has no valid signature"
    exit 1
  fi
  if grep -q "Android Debug" <<< "$certs"; then echo "FAIL  the APK is signed with a debug key"; exit 1; fi
  got=$(sed -n 's/^.*certificate SHA-256 digest: *//p' <<< "$certs" | sort -u)
  if [ "$got" != "$want" ]; then
    echo "FAIL  the APK is signed with another key"
    echo "expected: $want"
    echo "found:    ${got:-nothing}"
    exit 1
  fi
  echo "PASS  the APK is signed with the release key"
}

publish() {
  local tag=$1 files=$2 text
  verify "$files"
  signature "$files/sharelink-android.apk"
  text=$(notes "$tag")
  # The pictures of this version, which stay as they are.
  local images="https://raw.githubusercontent.com/infrahomeserver-max/sharelink/$tag/docs/images"
  local newest="https://github.com/infrahomeserver-max/sharelink/releases/latest/download"
  mkdir -p target
  cat > target/release-notes.md << EOF
**Android:** tap the button on the phone, or scan the code with its camera.

<a href="https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-android.apk"><img src="$images/download-android.png" alt="Download for Android" height="64" align="middle"></a>&nbsp;&nbsp;<img src="$images/qr-android.png" alt="QR code for the same download" width="148" align="middle">

**Linux and macOS**, in a terminal:

\`\`\`bash
curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.sh | sh
\`\`\`

**Windows**, in PowerShell:

\`\`\`powershell
irm https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.ps1 | iex
\`\`\`

<a href="$newest/sharelink-app-windows.zip"><img src="$images/download-windows.png" alt="Download for Windows" height="40"></a>&nbsp;<a href="$newest/sharelink-app-macos.zip"><img src="$images/download-macos.png" alt="Download for macOS" height="40"></a>

**Installed already?** Tap **Update** in the app.

These always get the newest version. The files of $tag are at the end of this page.

## What is new

$text

## Files

**Do not use it for sensitive files.** Its security has not been independently reviewed.

| System | App | Command line |
|---|---|---|
| Linux | \`sharelink-app-linux.tar.gz\` | \`sharelink-linux.tar.gz\` |
| Windows | \`sharelink-app-windows.zip\` | \`sharelink.exe\` |
| macOS | \`sharelink-app-macos.zip\` | \`sharelink-macos.tar.gz\` |
| Android | \`sharelink-android.apk\` | |

The Windows and macOS builds are not signed, so these systems show a warning. [Installing in detail](https://github.com/infrahomeserver-max/sharelink/blob/main/docs/INSTALL.md) says how to start them. On Android, remove a version older than 0.1.1 first, then pair again.

\`SHA256SUMS\` has the checksum of each file.
EOF
  # A normal release. gh keeps it as a draft until every file is uploaded.
  gh release create "$tag" --verify-tag --title "Sharelink $tag" \
    --notes-file target/release-notes.md --generate-notes "$files"/*
}

case "${1:-} $#" in
  'check 2') check "$2" ;;
  'notes 2') notes "$2" ;;
  'pack 3') pack "$2" "$3" ;;
  'signature 2') signature "$2" ;;
  'publish 3') check "$2" && publish "$2" "$3" ;;
  *) echo "Usage: release.sh check <tag> | notes <tag> | pack <builds> <files> | signature <apk> | publish <tag> <files>"; exit 2 ;;
esac
