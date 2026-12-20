#!/bin/bash
# Starts the app in an Android emulator, and checks that the first screen appears. This proves that
# the Rust core loads and runs on Android. Made for GitHub's Linux machines.
# Usage: android-smoke.sh <x86_64 apk>
set -euo pipefail
APK=$1
IMAGE="system-images;android-36;google_apis;x86_64"
APP=dev.sharelink.sharelink_app
TOOLS="$ANDROID_HOME/cmdline-tools/latest/bin"
PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"

"$TOOLS/sdkmanager" emulator platform-tools "$IMAGE" > /dev/null
echo no | "$TOOLS/avdmanager" create avd --force --name smoke --package "$IMAGE" > /dev/null
emulator -avd smoke -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect \
  > emulator.log 2>&1 &
trap 'kill %1 2>/dev/null || true' EXIT

if ! timeout 400 bash -c 'adb wait-for-device
  until [ "$(adb shell getprop sys.boot_completed | tr -d "\r")" = 1 ]; do sleep 2; done'; then
  echo "FAIL  the emulator did not start"
  tail -30 emulator.log
  exit 1
fi

adb install "$APK"
adb shell am start -W -n "$APP/.MainActivity"
for _ in $(seq 40); do
  # The dump fails while the screen is still changing.
  screen=$(adb exec-out uiautomator dump /dev/tty 2>/dev/null || true)
  if grep -q "Pair your first device" <<< "$screen"; then
    echo "PASS  the app starts"
    exit 0
  fi
  sleep 2
done
echo "FAIL  the first screen did not appear"
grep -oE '(text|content-desc)="[^"]+"' <<< "$screen" || true
adb logcat -d -t 400 | grep -iE "$APP|flutter|AndroidRuntime|DEBUG|rust" | tail -80
exit 1
