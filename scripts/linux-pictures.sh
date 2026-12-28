#!/bin/bash
# Starts the real Linux app once in light and once in dark, with two invented devices, and puts a
# picture of each into the log, for scripts/ci-pictures.sh. Needs Xvfb. Made for GitHub's machines.
# This also proves that the app uses the theme from its settings file.
# Usage: linux-pictures.sh <program>
set -euo pipefail
HERE=$(dirname "$(realpath "$0")")
PROGRAM=$(realpath "$1")
APP=
SCREEN=
trap 'kill $APP $SCREEN 2>/dev/null || true' EXIT

wait_for() { # wait_for <what> <command...>
  local what="$1"; shift
  for _ in $(seq 300); do
    if "$@" 2>/dev/null; then return; fi
    sleep 0.1
  done
  echo "FAIL  $what"
  tail -n 30 "$FOLDER/log" 2>/dev/null || true
  exit 1
}

number=90
for theme in light dark; do
  number=$((number + 1))
  FOLDER=$(mktemp -d)
  mkdir -p "$FOLDER/data/sharelink" "$FOLDER/screen" "$FOLDER/in"
  chmod 700 "$FOLDER/data/sharelink"
  printf 'name\tDesk\nfolder\t%s\ntheme\t%s\n' "$FOLDER/in" "$theme" > "$FOLDER/data/sharelink/settings"
  # Valid IDs that belong to no device.
  zeros=$(printf '0%.0s' $(seq 62))
  printf '00%s\tPhone\n01%s\tOffice laptop\n' "$zeros" "$zeros" > "$FOLDER/data/sharelink/devices"

  Xvfb ":$number" -screen 0 1280x720x24 -fbdir "$FOLDER/screen" > "$FOLDER/xvfb.log" 2>&1 &
  SCREEN=$!
  wait_for "the screen starts" test -S "/tmp/.X11-unix/X$number"
  HOME="$FOLDER" XDG_DATA_HOME="$FOLDER/data" DISPLAY=":$number" "$PROGRAM" > "$FOLDER/log" 2>&1 &
  APP=$!
  wait_for "the app starts in $theme" grep -q ': Ready' "$FOLDER/log"
  # Until the first screen is drawn, without a graphics card.
  sleep 4
  python3 "$HERE/xwd-to-png.py" "$FOLDER/screen/Xvfb_screen0" "$FOLDER/picture.png"
  base64 -w 1000 "$FOLDER/picture.png" | while read -r line; do echo "PICTURE linux-$theme $line"; done
  echo "PASS  a picture of the app in $theme"
  kill "$APP" "$SCREEN"
  wait "$APP" "$SCREEN" 2>/dev/null || true
  APP=
  SCREEN=
done
