#!/bin/bash
# Starts the app in an Android emulator, and checks that the first screen appears. This proves that
# the Rust core loads and runs on Android. The rest is in two parts, which CI runs side by side:
#   start  that the app starts on new phones, refuses to share its own files, and how it keeps the
#          device key
#   use    the camera, what the idle app needs, notifications with files from the command-line tool,
#          and pictures
#   update that the app updates itself, only with its own key and after Android's question
# Made for GitHub's Linux machines.
# Usage: android-smoke.sh start <x86_64 apk>
#        android-smoke.sh use <x86_64 apk> <command-line tool for this computer>
#        android-smoke.sh update <apk 9.9.8> <apk 9.9.9> <apk 9.9.9 with another key>
set -euo pipefail
PART=$1
APK=$2
case "$PART" in
  start) PHONES=3 ;;
  use) PHONES=1; CLI=$(realpath -e "$3") ;;
  update) PHONES=1; NEW=$(realpath -e "$3"); OTHER=$(realpath -e "$4") ;;
  *) echo "Usage: android-smoke.sh start <apk> | use <apk> <command-line tool> | update <apk> <apk> <apk>" >&2; exit 2 ;;
esac
IMAGE="system-images;android-36;google_apis;x86_64"
APP=dev.sharelink.sharelink_app
TOOLS="$ANDROID_HOME/cmdline-tools/latest/bin"
PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"

# The emulator and its image need several GB.
df -h "$ANDROID_HOME"
bash "$(dirname "$0")/ci-retry.sh" "$TOOLS/sdkmanager" emulator platform-tools "$IMAGE" > /dev/null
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
EMULATOR=
trap 'if [ -n "$EMULATOR" ]; then kill "$EMULATOR" 2>/dev/null || true; fi' EXIT

# Starts the emulator like a new phone, without anything from an earlier start.
boot() {
  # All of GitHub's 4 processors, since drawing the screen without a graphics card is slow.
  emulator -avd smoke -camera-back emulated -wipe-data -no-window -no-audio -no-boot-anim -no-snapshot \
    -gpu swiftshader_indirect -cores 4 -memory 4096 > emulator.log 2>&1 &
  EMULATOR=$!
  if ! timeout 400 bash -c 'adb wait-for-device
    until [ "$(adb shell getprop sys.boot_completed | tr -d "\r")" = 1 ]; do sleep 2; done'; then
    echo "FAIL  the emulator did not start"
    tail -30 emulator.log
    exit 1
  fi
  # On GitHub's slow machine, Android can say that its own System UI does not respond, and that
  # covers the app. If the app itself crashes, its screen is missing, which still fails below.
  adb shell settings put global hide_error_dialogs 1
}

shut_down() {
  kill "$EMULATOR"
  for _ in $(seq 60); do
    if ! kill -0 "$EMULATOR" 2>/dev/null; then
      EMULATOR=
      # Forgets the old emulator, so that nothing waits for it.
      adb kill-server
      return
    fi
    sleep 1
  done
  echo "FAIL  the emulator did not stop"
  exit 1
}

expect() { # expect <text on the screen> <what it proves>
  for _ in $(seq 40); do
    # The dump fails while the screen is still changing. It then gives the error instead.
    screen=$(adb exec-out uiautomator dump /dev/tty 2>&1 || true)
    if grep -q "$1" <<< "$screen"; then
      echo "PASS  $2"
      return
    fi
    sleep 2
  done
  echo "FAIL  $2: \"$1\" did not appear"
  explain || true
  exit 1
}

# Whether the app crashed, hangs, waits, or shows its screen without this script seeing it.
explain() {
  echo "--- last answer of the screen reader"
  echo "${screen:0:3000}"
  echo "--- steps of the start"
  steps
  echo "--- window in front, and load"
  adb shell dumpsys window | grep -E 'mCurrentFocus|mFocusedApp'
  adb shell uptime
  # For the next two: only an emulator image without Google Play allows root.
  bash "$(dirname "$0")/adb-root.sh"
  echo "--- data folder"
  adb shell ls -l "/data/data/$APP/no_backup/sharelink"
  pid=$(adb shell pidof "$APP" | tr -d '\r')
  echo "--- log of the app, process ${pid:-that is gone}"
  adb logcat -d -b crash | tail -60
  if [ -n "$pid" ]; then
    adb logcat -d --pid="$pid" | tail -150
    echo "--- what its threads do"
    adb shell debuggerd -b "$pid" | grep -vE '^ +#(0[6-9]|[1-9][0-9])' | head -400
  fi
  # As text, since only the log can be read later.
  echo "--- screenshot, PNG in base64"
  adb exec-out screencap -p | base64 -w 0
  echo
}

# Puts a screenshot into the log, for scripts/ci-pictures.sh. In short lines, which logs keep whole.
picture() { # picture <name>
  adb exec-out screencap -p | base64 -w 1000 | while read -r line; do echo "PICTURE $1 $line"; done
}
sharp() { # sharp <on|off>: a screen like a real phone's, on which icons can be judged
  if [ "$1" = on ]; then
    adb shell wm size 1080x2160
    adb shell wm density 420
  else
    adb shell wm size reset
    adb shell wm density reset
  fi
  sleep 5
}

# How long each step of the start took, from the app's own log.
steps() { adb logcat -d -s flutter:I | grep -o 'Sharelink start .*' || echo "no steps in the log"; }

# The very first start once failed in CI, with the same app that passed before and after. Only a
# new phone shows that: later starts are faster. Each failure ends the check, and nothing is tried
# again. The last phone is used for the rest.
for phone in $(seq "$PHONES"); do
  if [ "$phone" != 1 ]; then shut_down; fi
  boot
  adb install "$APK"
  adb shell am start -W -n "$APP/.MainActivity"
  expect "Pair your first device" "the app starts on new phone $phone of $PHONES"
  steps
done

if [ "$PART" = start ]; then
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
bash "$(dirname "$0")/adb-root.sh"
key_is_sealed "a new key is encrypted"
restart "head -c 32 /dev/urandom"
expect "Pair your first device" "the app starts with a key from an older version"
key_is_sealed "and encrypts it"
restart "echo damaged"
expect "needs to be paired again" "an unreadable key is explained"

# A new key and new settings each time, on a phone that has been running for a while.
for run in 1 2 3 4 5; do
  adb shell pm clear "$APP" > /dev/null
  adb shell am start -W -n "$APP/.MainActivity" > /dev/null
  expect "Pair your first device" "new start $run of 5"
done

# Android can close the screen and open a new one during the first start, for example when the theme
# changes. In 0.1.1, the new one then waited forever for the key. A new font weight does the same.
# It takes effect 0.1 to 0.3 seconds after the step it waits for, so it waits for different ones, to
# also hit the moment when the app encrypts its first key.
run=0
for step in "Asking Android for" "Starting the core" "begins to encrypt"; do
  run=$((run + 1))
  adb shell pm clear "$APP" > /dev/null
  adb logcat -c
  adb shell am start -n "$APP/.MainActivity" > /dev/null
  # In one command on the phone, since each adb call takes longer than the encryption.
  adb shell "timeout 60 sh -c 'until logcat -d -s flutter:I | grep -q \"$step\"; do sleep 0.02; done'
    settings put secure font_weight_adjustment $((run * 100))"
  expect "Pair your first device" "first start $run of 3 with a new screen in the middle"
  steps
  # Otherwise, this has tested nothing.
  if [ "$(steps | grep -c 'Loading the core')" -lt 2 ]; then
    echo "FAIL  Android did not open a new screen"
    exit 1
  fi
  key_is_sealed "and its key is encrypted"
  # The key must also fit the one in Android's key store.
  adb shell am force-stop "$APP"
  adb shell am start -W -n "$APP/.MainActivity" > /dev/null
  expect "Pair your first device" "and can be used at the next start"
done
exit 0
fi

# From here on, the part "use".
bash "$(dirname "$0")/adb-root.sh"

# The camera for pairing codes. The emulator has one that shows a moving test picture.
tap() { # tap <text or ID of a button>, scrolling down to it if needed
  local node= x y
  for _ in $(seq 20); do
    screen=$(adb exec-out uiautomator dump /dev/tty 2>&1 || true)
    node=$(grep -o "<node [^>]*$1[^>]*>" <<< "$screen" | grep 'clickable="true"' | head -1 || true)
    if [[ "$node" =~ bounds=\"\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]\" ]]; then
      x=$(((BASH_REMATCH[1] + BASH_REMATCH[3]) / 2))
      y=$(((BASH_REMATCH[2] + BASH_REMATCH[4]) / 2))
      echo "TAP  $1 at $x,$y in ${BASH_REMATCH[0]}, from and to (the phone's time):"
      adb shell "date +%T.%N; input tap $x $y; date +%T.%N"
      return
    fi
    # Both are on the pairing screen, and one of them stays in sight.
    if grep -q "Nearby devices\|Pairing link" <<< "$screen"; then adb shell input swipe 150 400 150 250 500; fi
    sleep 2
  done
  echo "FAIL  there is no \"$1\" to tap"
  explain || true
  exit 1
}

if [ "$PART" = update ]; then
  # The app is 9.9.8 and offers 9.9.9, which this computer serves. See ci-update-build.sh.
  DATA="/data/data/$APP/no_backup/sharelink"
  SITE="$RUNNER_TEMP/site/sharelink-test-server/v9.9.9"
  mkdir -p "$SITE"
  serve() { # serve <apk>
    cp "$1" "$SITE/sharelink-android.apk"
    (cd "$SITE" && sha256sum sharelink-android.apk > SHA256SUMS)
  }
  python3 -m http.server 29499 --bind 127.0.0.1 --directory "$RUNNER_TEMP/site" > server.log 2>&1 &
  SERVER=$!
  trap 'kill "$SERVER" "$EMULATOR" 2>/dev/null || true' EXIT
  adb reverse tcp:29499 tcp:29499
  # Google's own scan of new apps needs its servers.
  adb shell settings put global package_verifier_enable 0
  installed() { adb shell dumpsys package "$APP" | tr -d '\r' | grep -m 1 -o 'versionName=.*'; }
  key() { adb shell md5sum "$DATA/device.key"; }
  open_app() {
    adb shell am force-stop "$APP"
    adb shell am start -W -n "$APP/.MainActivity" > /dev/null
    expect "Version 9.9.9 is available" "the app offers the new version"
  }

  # As after a check that has found it. The file must belong to the app.
  adb shell am force-stop "$APP"
  adb shell "printf 'automatic\tno\ntold\tyes\nfound\t9.9.9\n' > $DATA/updates
    chown \$(stat -c %u:%g $DATA/device.key) $DATA/updates
    chmod 600 $DATA/updates
    restorecon $DATA/updates"
  before=$(key)
  serve "$OTHER"

  # The switch on Android's page has no name that could be tapped here.
  may_install() { adb shell appops set "$APP" REQUEST_INSTALL_PACKAGES "$1"; } # may_install <allow|default>

  open_app
  picture update
  tap 'content-desc="Update"'
  expect "Allow from this source" "one tap leads to Android's page for the permission"
  if grep -q GET server.log; then echo "FAIL  something was downloaded before that"; exit 1; fi
  adb shell input keyevent BACK
  expect "may not install updates" "without the permission, the app says so"
  picture update-refused
  if grep -q GET server.log; then echo "FAIL  it was downloaded anyway"; exit 1; fi

  tap 'content-desc="Try again"'
  expect "Allow from this source" "the page can be opened again"
  may_install allow
  adb shell input keyevent BACK
  expect "signed with another key" "the update goes on by itself, and one with another key is refused"
  serve "$NEW"

  # Android can close the app while its page is open.
  adb shell am force-stop "$APP"
  may_install default
  open_app
  tap 'content-desc="Update"'
  expect "Allow from this source" "the page opens once more"
  adb shell am force-stop "$APP"
  may_install allow
  adb shell am start -W -n "$APP/.MainActivity" > /dev/null
  expect "update this app" "the update goes on by itself after Android has closed the app, and Android asks"
  picture install
  if [ "$(installed)" != versionName=9.9.8 ]; then echo "FAIL  it did not wait for the answer"; exit 1; fi
  tap 'text="Cancel"'
  expect "Not updated: it was cancelled" "a no is respected"
  tap 'content-desc="Try again"'
  expect "update this app" "it can be tried again"
  tap 'text="Update"'
  for _ in $(seq 60); do if [ "$(installed)" = versionName=9.9.9 ]; then break; fi; sleep 1; done
  if [ "$(installed)" != versionName=9.9.9 ]; then
    echo "FAIL  the update is installed: $(installed)"
    adb logcat -d -s Sharelink:I PackageInstaller PackageInstallerSession PackageManager | tail -60
    explain || true
    exit 1
  fi
  echo "PASS  the update is installed"
  sleep 3
  adb shell am start -W -n "$APP/.MainActivity" > /dev/null
  expect "Pair your first device" "the new version starts"
  if grep -q "is available" <<< "$screen"; then echo "FAIL  it still offers an update"; exit 1; fi
  if [ "$(key)" != "$before" ]; then echo "FAIL  the device key has changed"; exit 1; fi
  if [ -n "$(adb shell ls "$DATA/update" 2>/dev/null)" ]; then echo "FAIL  the download is left over"; exit 1; fi
  echo "PASS  and keeps the device key, without the download"
  exit 0
fi

camera_allowed() { grep -q 'permission.CAMERA: granted=true' <<< "$(adb shell dumpsys package "$APP")"; }
camera_on() { # whether Android lists the app among those that use a camera now
  local users
  # The list ends with "]", or is "[]". After it comes a log, which also names the app.
  users=$(adb shell dumpsys media.camera | sed -n '/Active Camera Clients/,/\]\r*$/p')
  grep -q "$APP" <<< "$users"
}
adb shell pm clear "$APP" > /dev/null
adb shell am start -W -n "$APP/.MainActivity" > /dev/null
# A question from Android would cover this.
expect "Pair your first device" "the start does not ask for the camera"
tap "Pair a device"
expect "Nearby devices" "nor does the pairing screen"
if camera_allowed; then echo "FAIL  the camera is allowed without a question"; exit 1; fi
tap "Get Sharelink on another device"
expect "QR code with the link to the Android app" "it leads to a page for devices without Sharelink"
picture get-sharelink
adb shell input keyevent BACK
expect "Nearby devices\|Pairing link" "and back"
tap "Scan QR"
tap "permission_deny_button"
expect "may not use the camera" "refusing the camera is explained"
adb shell input keyevent BACK
tap "Scan QR"
tap "permission_allow_foreground_only_button"
expect "Camera picture" "the scanner shows what the camera sees"
# Otherwise, the checks that both are off would prove nothing.
if ! camera_allowed; then echo "FAIL  the check for the permission does not work"; exit 1; fi
if ! camera_on; then
  echo "FAIL  the check for a running camera does not work"
  adb shell dumpsys media.camera | head -60
  exit 1
fi
adb shell input keyevent BACK
expect "Nearby devices\|Pairing link" "and can be left"
# The app closes it when the screen is left. Android then needs a moment to stop it.
left=$(date +%s%N)
until ! camera_on; do
  if [ $((($(date +%s%N) - left) / 1000000)) -gt 5000 ]; then
    echo "FAIL  the camera stays on"
    adb shell dumpsys media.camera | head -60
    exit 1
  fi
  sleep 0.1
done
echo "PASS  the camera is off afterwards, seen after $((($(date +%s%N) - left) / 1000000)) ms"

# What the open app needs while nothing happens. Needs root, which the emulator has by now.
adb shell pm clear "$APP" > /dev/null
bash "$(dirname "$0")/idle.sh" android "$APP"

# Notifications, with files from this computer. The emulator hides the app behind its own network, so
# the app gets its fixed port, and the emulator passes that on.
LAPTOP="$RUNNER_TEMP/laptop"
laptop() { "$CLI" --identity "$LAPTOP" "$@"; }
may_notify() { grep -q 'permission.POST_NOTIFICATIONS: granted=true' <<< "$(adb shell dumpsys package "$APP")"; }
offer() { # offer <file>: sends in the background, and leaves the result in offer.log
  laptop send "$1" --to "$PHONE" --addr 127.0.0.1:29417 > offer.log 2>&1 < /dev/null &
}
logged() { # logged <words in offer.log> <what it proves>
  for _ in $(seq 30); do
    if grep -qi "$1" offer.log; then echo "PASS  $2"; return; fi
    sleep 1
  done
  echo "FAIL  $2"
  tail -c 2000 offer.log
  explain || true
  exit 1
}

# Taps a button of a notification once, and checks that the app gets it. In CI run 52271378237, a tap
# on "Pause" did nothing, and nobody could tell whether it had reached the app.
presses() { adb logcat -d -s Sharelink:I | grep -c "Notification button: $1" || true; }
press() { # press <Accept|Decline|Pause>
  local name=${1,,} before
  before=$(presses "$name")
  tap "text=\"$1\""
  for _ in $(seq 10); do
    if [ "$(presses "$name")" -gt "$before" ]; then
      echo "PASS  the app gets the tap on \"$1\""
      notification_log
      return
    fi
    sleep 1
  done
  echo "FAIL  the tap on \"$1\" did not reach the app"
  notification_log
  explain || true
  exit 1
}
# When Android got a new version of a notification, and which taps on buttons it saw.
notification_log() {
  echo "--- notifications, newest last"
  adb logcat -d -b events | grep -E 'notification_(enqueue|action_clicked|cancel)' | grep "$APP" \
    | tail -n 12 | cut -c 1-200 || true
  adb logcat -d -s Sharelink:I | grep "Notification button" | tail -n 3 || true
}

adb shell pm clear "$APP" > /dev/null
adb shell am start -W -n "$APP/.MainActivity" > /dev/null
expect "Pair your first device" "the start does not ask for notifications"
adb shell am force-stop "$APP"
SETTINGS="/data/data/$APP/no_backup/sharelink/settings"
# In two steps, so that the file still belongs to the app.
adb shell "sed 's/^\(lan_access.\).*/\1yes/' $SETTINGS > /data/local/tmp/settings"
adb shell "cat /data/local/tmp/settings > $SETTINGS"
adb emu redir add udp:29417:29417
# The app must know only the address in the link, not those that this computer announces. If it tries
# several at once, the emulator's network probably gives an answer the wrong sender: QEMU, on which
# it is based, remembers only the last address that a port has sent to. The answer is then lost, and
# pairing fails now and then with "did not answer". Finding devices is tested in the discovery job.
adb shell iptables -w -I INPUT -p udp --dport 5353 -j DROP
adb shell ip6tables -w -I INPUT -p udp --dport 5353 -j DROP
adb shell am start -W -n "$APP/.MainActivity" > /dev/null

(echo y; sleep 120) | laptop pair --name laptop > pair.log 2>&1 &
for _ in $(seq 20); do if grep -q '^sharelink://' pair.log; then break; fi; sleep 1; done
# The addresses come last. For the emulator, this computer has the address 10.0.2.2.
link=$(grep '^sharelink://' pair.log)
port=$(grep -oE '([0-9]+\.){3}[0-9]+:[0-9]+' <<< "$link" | sort -u | tail -n 1 | cut -d : -f 2)
link="${link%/*}/10.0.2.2:$port"
tap "Pair a device"
expect "Nearby devices" "the pairing screen opens"
# Android drops what is typed while no field has the focus. The field also moves when a nearby
# device appears, so that a tap can miss it.
field() { # field <attribute>: whether the link field has it now
  screen=$(adb exec-out uiautomator dump /dev/tty 2>&1 || true)
  grep -o '<node [^>]*android.widget.EditText[^>]*>' <<< "$screen" | grep -q "$1"
}
focused=
for try in 1 2 3 4 5; do
  tap "android.widget.EditText"
  sleep 1
  if field 'focused="true"'; then focused=yes; break; fi
  echo "tap $try did not give the link field the focus. The field is now:"
  grep -o '<node [^>]*android.widget.EditText[^>]*>' <<< "$screen" || echo "not on the screen"
done
if [ -z "$focused" ]; then
  echo "FAIL  the link field takes the focus"
  # Whether Android passed the taps on, to which window, and what it knows about a keyboard.
  echo "--- newest touches"
  adb shell dumpsys input | grep -A 25 -E 'RecentQueue|TouchStates' | head -120 || true
  echo "--- keyboard"
  adb shell dumpsys input_method | grep -E 'mInputShown|mCurMethodId|mCurFocusedWindow|mServedView|mSelectedMethodId' || true
  echo "--- everything that can be tapped or has the focus"
  grep -oE '<node [^>]*>' <<< "$screen" | grep -E 'clickable="true"|focused="true"' || true
  explain || true
  exit 1
fi
adb shell input text "'$link'"
expect "$link" "the link is typed in"
if grep -q "mInputShown=true" <<< "$(adb shell dumpsys input_method)"; then adb shell input keyevent BACK; fi
tap 'content-desc="Pair"'
# Stops at once if the app says why not, instead of waiting for a name that never comes.
expect "laptop\|did not work" "the app answers"
if grep -q "did not work" <<< "$screen"; then
  echo "FAIL  the app pairs with this computer: $(grep -o 'Pairing did not work[^"]*' <<< "$screen" | head -n 1)"
  echo "--- the other side, without its link, and the port in use: $port"
  grep -v '^sharelink://' pair.log || true
  explain || true
  exit 1
fi
expect "laptop" "the app pairs with this computer"
PHONE=$(laptop devices | cut -d ' ' -f 1)

head -c 1000 /dev/urandom > small.bin
if may_notify; then echo "FAIL  notifications are allowed without a question"; exit 1; fi
offer small.bin
expect "laptop wants to send you a file" "an offer is shown in the app"
tap 'content-desc="Decline"'
logged "declined" "declining in the app reaches the sender"
expect "Show notifications?" "then the app explains notifications"
picture explanation
tap 'content-desc="Continue"'
tap "permission_allow_button"
sleep 2
if ! may_notify; then echo "FAIL  notifications are not allowed"; exit 1; fi
echo "PASS  and Android asks to allow them"

# In the shade, texts are in "text". In the app, they are in "content-desc".
offer small.bin
expect "laptop wants to send you a file" "a second offer arrives"
adb shell cmd statusbar expand-notifications
expect 'text="laptop wants to send you a file"' "an offer is in the notifications"
picture offer
press Decline
logged "declined" "declining there reaches the sender"

# With another app in front. Large enough to still be running when the script looks.
truncate -s 2G large.bin
adb shell df -h /data
adb shell cmd statusbar collapse
adb shell input keyevent HOME
offer large.bin
sleep 3
adb shell cmd statusbar expand-notifications
expect 'text="laptop wants to send you a file"' "an offer is shown over other apps"
press Accept
# Android closes the notifications when the answered offer goes away.
sleep 3
adb shell cmd statusbar expand-notifications
expect 'text="Pause"' "accepting there starts the transfer, with its progress"
expect 'text="Cancel"' "which can be cancelled"
picture progress
press Pause
logged "paused" "pausing there reaches the sender"
adb shell cmd statusbar collapse
adb shell am start -W -n "$APP/.MainActivity" > /dev/null
# A screen reader also gets the number of active transfers and "Tab 2 of 2" from it.
tap 'content-desc="Transfers'
expect "Paused" "and the app shows it"
if grep -q "$APP" <<< "$(adb shell dumpsys notification --noredact | grep 'NotificationRecord(')"; then
  echo "FAIL  a notification is left over"
  exit 1
fi
echo "PASS  no notification is left over"

# The look, with a device and a transfer.
phone_mode() { # phone_mode <light|dark>
  adb shell cmd uimode night "$([ "$1" = dark ] && echo yes || echo no)"
  sleep 4
}
# Whether the icons in the phone's bars fit the app's theme. Android names what the window asks for
# in "apr=", and nothing there means light icons.
bars() { # bars <light|dark, the theme of the app> <what it proves>
  local window asked
  # Only the part about this window.
  window=$(adb shell dumpsys window windows | tr -d '\r' \
    | sed -n "/^ *Window #[0-9]* .*$APP.MainActivity}/,/^ *Window #/p")
  # Nothing found is the right answer in dark, and not an error.
  asked=$({ grep 'apr=' <<< "$window" | grep -oE 'LIGHT_(STATUS|NAVIGATION)_BARS' || true; } | sort -u | wc -l)
  if grep -q 'mAttrs=' <<< "$window"; then
    if [ "$1" = light ] && [ "$asked" = 2 ]; then echo "PASS  $2"; return; fi
    if [ "$1" = dark ] && [ "$asked" = 0 ]; then echo "PASS  $2"; return; fi
  fi
  echo "FAIL  $2: the phone's bars do not fit the $1 app"
  echo "$window"
  exit 1
}
leave_and_return() {
  adb shell input keyevent HOME
  sleep 2
  adb shell am start -W -n "$APP/.MainActivity" > /dev/null
  sleep 3
}
choose_theme() { # choose_theme <light|dark|system>: starts the app again with it
  adb shell am force-stop "$APP"
  adb shell "sed 's/^\(theme.\).*/\1$1/' $SETTINGS > /data/local/tmp/settings"
  adb shell "cat /data/local/tmp/settings > $SETTINGS"
  if ! grep -q "$1" <<< "$(adb shell grep theme "$SETTINGS")"; then
    echo "FAIL  the theme is not in the settings"
    exit 1
  fi
  adb shell am start -W -n "$APP/.MainActivity" > /dev/null
  expect "laptop" "the app starts with the theme $1"
  sleep 4
}
sharp on
phone_mode light
expect "Paused" "the transfer is still there"
bars dark "a new app is dark, with fitting icons in the bars, on a light phone"
picture app-transfer
choose_theme system
for mode in light dark; do
  phone_mode "$mode"
  expect "laptop" "the app is still there in $mode"
  bars "$mode" "the icons in the bars follow a phone that gets $mode"
  picture "app-$mode"
done
# A chosen theme wins over the system, also after a restart and after another app.
for mode in light dark; do
  other=$([ "$mode" = light ] && echo dark || echo light)
  phone_mode "$other"
  choose_theme "$mode"
  bars "$mode" "the icons in the bars fit the $mode app on a $other phone"
  picture "app-$mode-on-$other"
  leave_and_return
  bars "$mode" "also after returning from another app"
  phone_mode "$mode"
  phone_mode "$other"
  bars "$mode" "and after the phone has changed its own theme"
done
phone_mode light

# The icon among the other apps.
adb shell input keyevent HOME
sleep 3
# The first swipe opens the list, and the others scroll it. The launcher can miss one while it adapts
# to the new size of the screen.
for _ in $(seq 6); do
  adb shell input swipe 540 1300 540 400 300
  sleep 3
  screen=$(adb exec-out uiautomator dump /dev/tty 2>&1 || true)
  if grep -q "Sharelink" <<< "$screen"; then break; fi
done
expect "Sharelink" "the app is in the list of apps"
picture icon
sharp off
