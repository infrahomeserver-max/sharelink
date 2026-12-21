#!/bin/bash
# Publishes test builds on GitHub's Releases page. Runs in CI, for version tags only.
# Usage: release.sh check <tag>              checks that the tag fits the version numbers
#        release.sh publish <tag> <folder>   publishes the builds found in the folder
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
  # Only test releases for now: a real one needs signed builds.
  if ! [[ "$1" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)-test[0-9]+$ ]] || [ "${BASH_REMATCH[1]}" != "$core" ]; then
    echo "FAIL  the tag must look like v$core-test1, not $1"
    exit 1
  fi
  echo "PASS  the tag fits version $core"
}

publish() {
  local tag=$1 folder=$2 out file found
  out="$folder/files"
  mkdir "$out"
  for file in "${FILES[@]}"; do
    # Each build is in a folder with the name of its artifact.
    found=$(find "$folder" -mindepth 2 -maxdepth 2 -type f -name "$file" -not -path "$out/*")
    if [ ! -f "$found" ]; then
      echo "FAIL  expected $file once, found: ${found:-nothing}"
      exit 1
    fi
    mv "$found" "$out/"
  done
  (cd "$out" && sha256sum "${FILES[@]}" > SHA256SUMS)
  cat > "$folder/notes.md" << 'EOF'
**Test version. Do not use it for sensitive files.** Its security has not been independently reviewed.

| System | App | Command line |
|---|---|---|
| Linux | `sharelink-app-linux.tar.gz` | `sharelink-linux.tar.gz` |
| Windows | `sharelink-app-windows.zip` | `sharelink.exe` |
| macOS | `sharelink-app-macos.zip` | `sharelink-macos.tar.gz` |
| Android | `sharelink-android.apk` | |

The builds are not signed, so Windows and macOS show a warning. The README says how to start them. On Android, remove an older version first, then pair again.

`SHA256SUMS` has the checksum of each file.
EOF
  gh release create "$tag" --verify-tag --prerelease --title "Sharelink $tag" \
    --notes-file "$folder/notes.md" "$out"/*
}

case "${1:-}" in
  check) check "$2" ;;
  publish) check "$2" && publish "$2" "$3" ;;
  *) echo "Usage: release.sh check <tag> | publish <tag> <folder>"; exit 2 ;;
esac
