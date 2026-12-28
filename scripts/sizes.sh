#!/usr/bin/env bash
# How big is a build, and which parts make it so?
# Usage: bash scripts/sizes.sh apk <file.apk> | folder <app folder> [packed file]
# Prints lines that start with SIZE, in bytes: what is downloaded, and what it
# takes unpacked.
set -euo pipefail

part() { printf 'SIZE  %-28s %10d %10d\n' "$1" "$2" "$3"; }

printf 'SIZE  %-28s %10s %10s\n' part download unpacked
case "$1" in
  apk)
    unzip -v "$2" | awk '
      # Lines of files: length, method, size, compressed by, date, time, checksum, name.
      $1 ~ /^[0-9]+$/ && NF >= 8 {
        name = $8
        if (name ~ /libsharelink_bridge/) part = "Rust library"
        else if (name ~ /libflutter/) part = "Flutter engine"
        else if (name ~ /libapp/) part = "Dart code"
        else if (name ~ /\.dex$/) part = "Android code"
        else if (name ~ /\/fonts\//) part = "Fonts"
        else if (name ~ /flutter_assets/) part = "Assets and licenses"
        else if (name ~ /^res/) part = "Android resources, icons"
        else part = "Other"
        packed[part] += $3; full[part] += $1
      }
      END { for (part in packed) printf "SIZE  %-28s %10d %10d\n", part, packed[part], full[part] }
    ' | sort -k 1,1 -k 2
    part "Whole APK" "$(wc -c < "$2")" "$(unzip -v "$2" | awk 'END { print $1 }')"
    ;;
  folder)
    find "$2" -type f -size +100k | sort | while read -r file; do
      part "$(basename "$file")" "$(gzip -c "$file" | wc -c)" "$(wc -c < "$file")"
    done
    part "Whole folder" "$(tar -czf - -C "$2" . | wc -c)" "$(find "$2" -type f -exec cat {} + | wc -c)"
    # What users really download, if it is given.
    if [ $# -gt 2 ]; then part "$(basename "$3")" "$(wc -c < "$3")" 0; fi
    ;;
esac
