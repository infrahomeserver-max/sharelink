#!/usr/bin/env bash
# How do the release settings of Cargo change the size of the app's Rust library,
# and the speed of a transfer?
# Usage, from the project folder:
#   bash scripts/compare-profiles.sh build [variants]   all of them take many minutes
#   bash scripts/compare-profiles.sh build-speed [variants]   only what "speed" needs
#   bash scripts/compare-profiles.sh size [variants]    their sizes, also compressed
#   bash scripts/compare-profiles.sh speed <variant> [local|files] [pairs, 24]
# "speed" compares a variant with "now". Run nothing else meanwhile.
# Everything is kept in target/profiles/. Also runs on GitHub's machines, with their own Rust.
set -euo pipefail
if [ -d .toolchain ]; then . scripts/env.sh; fi
BASE="$PWD/target/profiles"
LIB=release/libsharelink_bridge.so
ALL=(now strip thin1 fat1 fat1s)
mkdir -p "$BASE" target/logs

settings() { # settings <variant>: link-time optimization, codegen units, strip, level
  case "$1" in
    # What releases up to 0.1.5 had.
    now) echo thin 16 none 3 ;;
    strip) echo thin 16 symbols 3 ;;
    thin1) echo thin 1 symbols 3 ;;
    fat1) echo fat 1 symbols 3 ;;
    fat1s) echo fat 1 symbols s ;;
    *) echo "unknown variant: $1" >&2; exit 2 ;;
  esac
}

build() { # build <variant> <what to build...>
  local name="$1" lto units strip level
  shift
  read -r lto units strip level <<< "$(settings "$name")"
  echo "building $name: $*"
  if ! CARGO_TARGET_DIR="$BASE/$name" \
    CARGO_PROFILE_RELEASE_LTO="$lto" \
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS="$units" \
    CARGO_PROFILE_RELEASE_STRIP="$strip" \
    CARGO_PROFILE_RELEASE_OPT_LEVEL="$level" \
    cargo build --release --locked "$@" >> "target/logs/profile-$name.log" 2>&1; then
    tail -n 40 "target/logs/profile-$name.log"
    exit 1
  fi
}

COMMAND="${1:-}"
shift || true
case "$COMMAND" in
  build | build-speed)
    if [ $# = 0 ]; then set -- "${ALL[@]}"; fi
    for name in "$@"; do
      : > "target/logs/profile-$name.log"
      if [ "$COMMAND" = build ]; then build "$name" -p sharelink-bridge --lib; fi
      build "$name" -p sharelink-net --example stages
    done
    ;;
  size)
    if [ $# = 0 ]; then set -- "${ALL[@]}"; fi
    for name in "$@"; do
      file="$BASE/$name/$LIB"
      printf '%-6s %10d bytes, compressed %10d\n' "$name" \
        "$(stat -c %s "$file")" "$(gzip -9 -c "$file" | wc -c)"
    done
    ;;
  speed)
    NEW="$1"
    MODE="${2:-local}"
    WORK="$BASE/work"
    LOG="target/logs/compare-profiles-$NEW-$MODE.log"
    rm -rf "$WORK"
    mkdir -p "$WORK"
    trap 'rm -rf "$WORK"' EXIT
    one() {
      "$BASE/$1/release/examples/stages" "$WORK" "$MODE" | tr -d '\r' |
        awk -v name="$1" '/MB\/s/ { print name, $(NF - 1) }' >> "$LOG"
    }
    # Not counted: the first run fills the disk's cache.
    one now
    : > "$LOG"
    for pair in $(seq "${3:-24}"); do
      if [ $((pair % 2)) = 0 ]; then
        one now
        one "$NEW"
      else
        one "$NEW"
        one now
      fi
    done
    awk -v mode="$MODE" -v new="$NEW" '
      { speed[$1 == "now" ? "now" : "new"] = $2; total[$1 == "now" ? "now" : "new"] += $2 }
      NR % 2 == 0 {
        change = log(speed["new"] / speed["now"])
        sum += change; squares += change * change; n++
      }
      END {
        mean = sum / n
        printf "SPEED %s: now %.0f MB/s, %s %.0f MB/s\n", mode, total["now"] / n, new, total["new"] / n
        printf "SPEED %s: %s against now: %+.1f%%, give or take %.1f, in %d pairs\n", mode, new,
          mean * 100, sqrt((squares / n - mean * mean) / (n - 1)) * 100, n
      }' "$LOG"
    ;;
  *) echo "Usage: compare-profiles.sh build | build-speed | size | speed" >&2; exit 2 ;;
esac
