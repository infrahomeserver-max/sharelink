#!/bin/bash
# Updates the real desktop app from version 9.9.8 to 9.9.9, both built here, from a server on this
# machine. First with a damaged file, which must change nothing. A new version that does not start
# is tested in crates/sharelink-core/tests/install.rs. Made for GitHub's machines.
# These builds start the update by themselves, since nothing can tap here. No other build does.
# Usage, from the project folder: ci-update-test.sh linux|windows|macos
set -euo pipefail
SYSTEM=$1
TEMP=$RUNNER_TEMP
PYTHON=python3
case "$SYSTEM" in
  linux) BUILT=app/build/linux/x64/release/bundle TOP=sharelink-app PROGRAM=sharelink_app FILE=sharelink-app-linux.tar.gz ;;
  windows)
    BUILT=app/build/windows/x64/runner/Release TOP=sharelink-app PROGRAM=sharelink_app.exe FILE=sharelink-app-windows.zip
    TEMP=$(cygpath -u "$TEMP") PYTHON=python
    ;;
  macos)
    BUILT=app/build/macos/Build/Products/Release/sharelink_app.app TOP=sharelink_app.app
    PROGRAM=Contents/MacOS/sharelink_app FILE=sharelink-app-macos.zip
    ;;
  *) echo "Usage: ci-update-test.sh linux|windows|macos" >&2; exit 2 ;;
esac
WORK="$TEMP/update-test"
SITE="$WORK/site/sharelink-test-server/v9.9.9"
PLACE="$WORK/place"
APP="$PLACE/$TOP"
BUSY="$PLACE/.sharelink-update"
rm -rf "$WORK"
mkdir -p "$SITE" "$PLACE" "$WORK/home"

build() { # build <version>
  bash scripts/ci-update-build.sh "$1"
  (cd app && flutter build "$SYSTEM" --release --no-pub --split-debug-info=build/symbols)
  if ! LC_ALL=C grep -raqF "$1 (build " "$BUILT"; then echo "FAIL  the build is not $1"; exit 1; fi
  # The proof that such a build can never be released.
  if bash scripts/build-version.sh check "$BUILT"; then
    echo "FAIL  a build with a test server passes the check for a release"
    exit 1
  fi
  mkdir "$WORK/$1"
  mv "$BUILT" "$WORK/$1/$TOP"
}
build 9.9.8
build 9.9.9
mv "$WORK/9.9.8/$TOP" "$APP"
(
  cd "$WORK/9.9.9"
  case "$SYSTEM" in
    linux) tar -czf "$SITE/$FILE" "$TOP" ;;
    windows) 7z a -bso0 "$(cygpath -w "$SITE/$FILE")" "$TOP" ;;
    macos) ditto -c -k --keepParent "$TOP" "$SITE/$FILE" ;;
  esac
)

"$PYTHON" -m http.server 29499 --bind 127.0.0.1 --directory "$WORK/site" > "$WORK/server.log" 2>&1 &
SERVER=$!
stop_app() {
  if [ "$SYSTEM" = windows ]; then taskkill //F //IM sharelink_app.exe > /dev/null 2>&1 || true
  else pkill -9 -f "$PLACE/" || true; fi
}
trap 'stop_app; kill $SERVER 2>/dev/null || true' EXIT

running() {
  if [ "$SYSTEM" = windows ]; then tasklist //FI "IMAGENAME eq sharelink_app.exe" | grep -q sharelink_app
  else pgrep -f "$PLACE/$TOP/" > /dev/null; fi
}
version() { "$APP/$PROGRAM" --sharelink-version | tr -d '\r'; }
fail() {
  echo "FAIL  $1"
  echo "--- the folder of the app"
  ls -laR "$PLACE" | head -80 || true
  for note in failed started swapped; do
    if [ -e "$BUSY/$note" ]; then echo "--- $note: $(cat "$BUSY/$note")"; fi
  done
  echo "--- server"
  cat "$WORK/server.log"
  echo "--- app"
  tail -50 "$WORK/app.log" || true
  exit 1
}

export HOME="$WORK/home" XDG_DATA_HOME="$WORK/home/data" LOCALAPPDATA="$WORK/home/data"
if [ "$SYSTEM" = windows ]; then LOCALAPPDATA=$(cygpath -w "$LOCALAPPDATA"); fi
DATA="$XDG_DATA_HOME/sharelink"
if [ "$SYSTEM" = macos ]; then DATA="$HOME/Library/Application Support/sharelink"; fi
mkdir -p "$DATA"
chmod 700 "$DATA"
start_app() {
  # As after a check that has found the new version.
  printf 'automatic\tno\ntold\tyes\nfound\t9.9.9\n' > "$DATA/updates"
  "$APP/$PROGRAM" > "$WORK/app.log" 2>&1 &
}
sums() { # sums <file that it is for>
  local sum
  if command -v sha256sum > /dev/null; then sum=$(sha256sum < "$1"); else sum=$(shasum -a 256 < "$1"); fi
  printf '%s  %s\n' "${sum:0:64}" "$FILE" > "$SITE/SHA256SUMS"
}

if [ "$(version)" != "sharelink 9.9.8 $SYSTEM" ]; then fail "the old version says \"$(version)\""; fi
echo "PASS  the program tells its version without opening a window"

echo "something else" > "$WORK/other"
sums "$WORK/other"
start_app
for _ in $(seq 60); do
  if grep -q "GET .*$FILE" "$WORK/server.log"; then break; fi
  sleep 1
done
grep -q "GET .*$FILE" "$WORK/server.log" || fail "the app downloads the update"
sleep 10
running || fail "the app still runs after a damaged download"
if [ -e "$BUSY" ]; then fail "nothing was unpacked"; fi
if [ -n "$(find "$DATA/update" -name '*.part' 2>/dev/null)" ]; then fail "the damaged file was deleted"; fi
stop_app
sleep 2
if [ "$(version)" != "sharelink 9.9.8 $SYSTEM" ]; then fail "a damaged download changed the app"; fi
echo "PASS  a damaged download is deleted and changes nothing"

sums "$SITE/$FILE"
start_app
# Only looks at names here: Windows cannot rename a folder with an open file in it. The old version
# was built before the new one, so the program itself tells them apart.
before=$(ls -id "$APP" | cut -d ' ' -f 1)
for _ in $(seq 180); do
  now=$( (ls -id "$APP" 2>/dev/null || true) | cut -d ' ' -f 1)
  if [ -e "$BUSY/failed" ]; then fail "the update works"; fi
  if [ -n "$now" ] && [ "$now" != "$before" ] && [ ! -e "$BUSY/busy" ]; then break; fi
  sleep 1
done
# A crash shortly after it counts as a failure too.
sleep 5
if [ "$(version)" != "sharelink 9.9.9 $SYSTEM" ]; then fail "after the update, it says \"$(version)\""; fi
running || fail "the new version runs"
if [ -e "$BUSY/old" ] || [ -e "$BUSY/failed" ]; then fail "the old version is gone"; fi
echo "PASS  the app updates itself and starts again"
if [ "$SYSTEM" != macos ] && [ -n "$(find "$DATA/update" -name '*.part' 2>/dev/null)" ]; then
  fail "the download was deleted"
fi
stop_app
sleep 2
# Windows keeps the files of the helper until then.
start_app
for _ in $(seq 30); do if [ ! -e "$BUSY" ]; then break; fi; sleep 1; done
if [ -e "$BUSY" ]; then fail "nothing is left over"; fi
running || fail "it starts again"
echo "PASS  it starts once more, and nothing is left over"
