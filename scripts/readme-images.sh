#!/usr/bin/env bash
# Draws the pictures for the README and the release pages into docs/images/: the download buttons, the
# QR code, and two screenshots. Takes the screenshots from scripts/screenshots.sh, so run that first.
# Usage, from the project folder: bash scripts/readme-images.sh
set -u
. scripts/env.sh
LOG="$SHARELINK_ROOT/target/logs/readme-images.log"
mkdir -p "$SHARELINK_ROOT/target/logs" docs/images
for picture in desktop-dark cards-phone; do
  if [ ! -f "target/screenshots/$picture.png" ]; then
    echo "FAIL  no target/screenshots/$picture.png. Run: bash scripts/screenshots.sh"
    exit 1
  fi
done
cp target/screenshots/desktop-dark.png docs/images/app-dark.png
cp target/screenshots/cards-phone.png docs/images/app-light.png
cd app || exit 1
if flutter test --no-pub tool/readme_images.dart > "$LOG" 2>&1; then
  echo "PASS  pictures, in docs/images/"
else
  echo "FAIL  pictures, see $LOG"
  tail -n 60 "$LOG"
  exit 1
fi
