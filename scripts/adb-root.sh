#!/usr/bin/env bash
# Gives the debug service of the emulator root rights, and checks that it has them.
# Usage: bash scripts/adb-root.sh
# The service can close the connection when it is asked, as in CI run 52307574228: "unable to
# connect for root: closed". So it is asked up to 5 times. This only prepares the test: nothing
# that the app does is tried again. Only an emulator image without Google Play allows root.
set -uo pipefail
for try in 1 2 3 4 5; do
  timeout 30 adb root || echo "adb root did not work, try $try of 5"
  # The service starts again with the new rights.
  timeout 60 adb wait-for-device || true
  if [ "$(timeout 30 adb shell id -u | tr -d '\r')" = 0 ]; then exit 0; fi
  sleep "${ADB_ROOT_PAUSE:-3}"
done
echo "FAIL  the emulator does not give root rights"
adb devices
exit 1
