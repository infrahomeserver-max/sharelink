#!/bin/bash
# Starts the app in an Android emulator, and checks that the first screen appears. This proves that
# the Rust core loads and runs on Android. Then checks that the app refuses to share its own files,
# and how it keeps the device key.
# Made for GitHub's Linux machines.
# Usage: android-smoke.sh <x86_64 apk>
set -euo pipefail
APK=$1
IMAGE="system-images;android-36;google_apis;x86_64"
APP=dev.sharelink.sharelink_app
TOOLS="$ANDROID_HOME/cmdline-tools/latest/bin"
PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"

# The emulator and its image need several GB.
df -h "$ANDROID_HOME"
"$TOOLS/sdkmanager" emulator platform-tools "$IMAGE" > /dev/null
df -h "$ANDROID_HOME"
# Without this, the two programs can use different folders: on GitHub's machine, the emulator
# did not find the device that avdmanager had made.
export ANDROID_AVD_HOME="$HOME/.android/avd"
mkdir -p "$ANDROID_AVD_HOME"
echo no | "$TOOLS/avdmanager" create avd --force --name smoke --package "$IMAGE" > /dev/null
if ! grep -qx smoke <<< "$(emulator -list-avds)"; then
  echo "FAIL  the emulator does not find the virtual device"
  exit 1
fi
# All of GitHub's 4 processors, since drawing the screen without a graphics card is slow.
emulator -avd smoke -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect \
  -cores 4 -memory 4096 > emulator.log 2>&1 &
trap 'kill %1 2>/dev/null || true' EXIT

if ! timeout 400 bash -c 'adb wait-for-device
  until [ "$(adb shell getprop sys.boot_completed | tr -d "\r")" = 1 ]; do sleep 2; done'; then
  echo "FAIL  the emulator did not start"
  tail -30 emulator.log
  exit 1
fi

expect() { # expect <text on the screen> <what it proves>
  for _ in $(seq 40); do
    # The dump fails while the screen is still changing.
    screen=$(adb exec-out uiautomator dump /dev/tty 2>/dev/null || true)
    if grep -q "$1" <<< "$screen"; then
      echo "PASS  $2"
      return
    fi
    sleep 2
  done
  echo "FAIL  $2: \"$1\" did not appear"
  grep -oE '(text|content-desc)="[^"]+"' <<< "$screen" || true
  adb logcat -d -t 400 | grep -iE "$APP|flutter|AndroidRuntime|DEBUG|rust" | tail -80
  exit 1
}

# On GitHub's slow machine, Android can say that its own System UI does not respond, and that
# covers the app. If the app itself crashes, its screen is missing, which still fails below.
adb shell settings put global hide_error_dialogs 1
adb install "$APK"
adb shell am start -W -n "$APP/.MainActivity"
expect "Pair your first device" "the app starts"

# Another app must not get the app to send its own private files.
adb shell am start -W -n "$APP/.MainActivity" -a android.intent.action.SEND -t text/plain \
  --eu android.intent.extra.STREAM "file:///data/data/$APP/no_backup/sharelink/device.key"
expect "Sharelink can only send files" "sharing a private file is refused"

# The device key. Only an emulator image without Google Play allows root.
KEY="/data/data/$APP/no_backup/sharelink/device.key"
key_is_sealed() { # key_is_sealed <what it proves>
  # Version, IV, key and tag. A plain key has 32 bytes.
  size=$(adb shell stat -c %s "$KEY" | tr -d '\r')
  if [ "$size" = 61 ]; then echo "PASS  $1"; return; fi
  echo "FAIL  $1: the key file has $size bytes"
  exit 1
}
restart() {
  adb shell am force-stop "$APP"
  adb shell "$1 > $KEY"
  adb shell am start -W -n "$APP/.MainActivity"
}
adb root
adb wait-for-device
key_is_sealed "a new key is encrypted"
restart "head -c 32 /dev/urandom"
expect "Pair your first device" "the app starts with a key from an older version"
key_is_sealed "and encrypts it"
restart "echo damaged"
expect "needs to be paired again" "an unreadable key is explained"
