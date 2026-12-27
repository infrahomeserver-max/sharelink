#!/bin/bash
# Measures what the open app needs while it does nothing: processor time, wakeups and memory. Only
# prints numbers, and never fails because of them, since the machines in CI differ.
# Usage: idle.sh linux <program>    starts the program, needs a screen (xvfb-run)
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

case "$1" in
  linux)
    FOLDER=$(mktemp -d)
    export HOME="$FOLDER" XDG_DATA_HOME="$FOLDER"
    start=$(date +%s%N)
    "$2" > "$FOLDER/log" 2>&1 &
    pid=$!
    trap 'kill $pid 2>/dev/null || true' EXIT
    until grep -q ': Ready' "$FOLDER/log"; do
      if ! kill -0 $pid || [ $((($(date +%s%N) - start) / 1000000000)) -gt 60 ]; then
        echo "FAIL  the app did not start"
        tail -n 30 "$FOLDER/log"
        exit 1
      fi
      sleep 0.01
    done
    echo "IDLE  start: $((($(date +%s%N) - start) / 1000000)) ms until the core is ready"
    sleep 20
    pid=$pid time=$TIME sh -c "$PROBE"
    ;;
  android)
    # Everything that Android keeps of the app itself, with what it unpacked and compiled.
    apk=$(adb shell pm path "$2" | tr -d '\r' | head -n 1)
    adb shell du -sk "$(dirname "${apk#package:}")" | awk '{ print "IDLE  installed size: " $1 " kB" }'
    for _ in 1 2 3; do
      adb shell am force-stop "$2"
      adb shell am start -W -n "$2/.MainActivity" | grep TotalTime | sed 's/^/IDLE  start: /'
      sleep 3
    done
    sleep 20
    pid=$(adb shell pidof "$2" | tr -d '\r')
    adb shell "pid=$pid; time=$TIME; $PROBE"
    ;;
  *) echo "Usage: idle.sh linux <program> | android <app ID>" >&2; exit 2 ;;
esac
