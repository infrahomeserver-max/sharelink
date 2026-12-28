#!/bin/bash
# Measures how fast the app starts, and what it needs while it is open and does nothing: processor
# time, wakeups and memory. Only prints numbers, and never fails because of them, since the machines
# in CI differ.
# Usage: idle.sh linux|macos|windows <program>   starts the program. Linux needs a screen (xvfb-run)
#        idle.sh android <app ID>   the app must be running in an emulator that allows root
set -euo pipefail
TIME=30

# Runs on the device. Sums over all threads. A tick is 10 ms.
PROBE='
ticks() { set -- $(cat /proc/$pid/stat); echo $((${14} + ${15})); }
switches() {
  sum=0
  for n in $(cat /proc/$pid/task/*/status | grep ^voluntary | tr -dc "0-9\n"); do sum=$((sum + n)); done
  echo $sum
}
t=$(ticks); s=$(switches)
sleep $time
t=$(($(ticks) - t)); s=$(($(switches) - s))
echo "IDLE  processor: $((t * 10 / time)).$((t * 100 / time % 10)) thousandths of one core, wakeups: $((s / time)) a second"
grep -E "^(Pss|Pss_Anon|Pss_File):" /proc/$pid/smaps_rollup | while read name size unit; do echo "IDLE  memory $name $((size / 1024)) MB"; done
echo "IDLE  threads: $(ls /proc/$pid/task | wc -l)"
'

# In milliseconds. Not with "date", which has only whole seconds on macOS.
now() { perl -MTime::HiRes=time -e 'printf "%d", time * 1000'; }

# Starts the program 5 times, and leaves the last one running as $pid.
start_desktop() { # start_desktop <program>
  FOLDER=$(mktemp -d)
  export HOME="$FOLDER" XDG_DATA_HOME="$FOLDER" LOCALAPPDATA="$FOLDER"
  if command -v cygpath > /dev/null; then LOCALAPPDATA=$(cygpath -w "$FOLDER"); fi
  pid=
  trap 'kill $pid 2>/dev/null || true' EXIT
  local times=() start
  for round in 1 2 3 4 5; do
    if [ -n "$pid" ]; then
      kill "$pid"
      wait "$pid" 2>/dev/null || true
    fi
    start=$(now)
    "$1" > "$FOLDER/log" 2>&1 &
    pid=$!
    until grep -q ': Ready' "$FOLDER/log"; do
      if ! kill -0 "$pid" 2>/dev/null || [ $(($(now) - start)) -gt 60000 ]; then
        echo "FAIL  the app did not start"
        tail -n 30 "$FOLDER/log"
        exit 1
      fi
      sleep 0.01
    done
    times+=($(($(now) - start)))
    sleep 2
  done
  echo "IDLE  start: ${times[0]} ms until the core is ready the first time," \
    "then ${times[1]}, ${times[2]}, ${times[3]} and ${times[4]}"
}

case "$1" in
  linux)
    start_desktop "$2"
    sleep 20
    pid=$pid time=$TIME sh -c "$PROBE"
    ;;
  macos)
    start_desktop "$2"
    sleep 20
    # Minutes, seconds and hundredths, such as 0:01.25.
    used() { ps -o cputime= -p "$pid" | awk -F '[:.]' '{ print ($1 * 60 + $2) * 1000 + $3 * 10 }'; }
    before=$(used)
    sleep $TIME
    awk -v ms=$(($(used) - before)) -v time=$TIME \
      'BEGIN { printf "IDLE  processor: %.1f thousandths of one core\n", ms / time }'
    ps -o rss= -p "$pid" | awk '{ printf "IDLE  memory in use, also shared: %d MB\n", $1 / 1024 }'
    ;;
  windows)
    start_desktop "$2"
    sleep 20
    # The number that bash knows is not the one that Windows has.
    powershell -NoProfile -Command "
      \$p = Get-Process sharelink_app | Select-Object -First 1
      \$before = \$p.TotalProcessorTime.TotalMilliseconds
      Start-Sleep $TIME
      \$p.Refresh()
      \$used = (\$p.TotalProcessorTime.TotalMilliseconds - \$before) / $TIME
      'IDLE  processor: {0:N1} thousandths of one core' -f \$used
      'IDLE  memory in use, also shared: {0:N0} MB' -f (\$p.WorkingSet64 / 1MB)
      'IDLE  memory of its own: {0:N0} MB' -f (\$p.PrivateMemorySize64 / 1MB)
      'IDLE  threads: {0}' -f \$p.Threads.Count"
    ;;
  android)
    # Everything that Android keeps of the app itself, with what it unpacked and compiled.
    apk=$(adb shell pm path "$2" | tr -d '\r' | head -n 1)
    adb shell du -sk "$(dirname "${apk#package:}")" | awk '{ print "IDLE  installed size: " $1 " kB" }'
    for _ in 1 2 3 4 5; do
      adb shell am force-stop "$2"
      adb shell am start -W -n "$2/.MainActivity" | grep TotalTime | sed 's/^/IDLE  start: /'
      sleep 3
    done
    sleep 20
    pid=$(adb shell pidof "$2" | tr -d '\r')
    adb shell "pid=$pid; time=$TIME; $PROBE"
    ;;
  *) echo "Usage: idle.sh linux|macos|windows <program> | android <app ID>" >&2; exit 2 ;;
esac
