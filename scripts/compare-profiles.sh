#!/usr/bin/env bash
# How do the release settings of Cargo change the size of the app's Rust library,
# and the speed of a transfer?
# Usage, from the project folder:
#   bash scripts/compare-profiles.sh build           builds each variant, takes minutes
#   bash scripts/compare-profiles.sh size            their sizes, also compressed
#   bash scripts/compare-profiles.sh speed <variant> [local|files] [pairs, 24]
# "speed" compares a variant with "now". Run nothing else meanwhile.
# Everything is kept in target/profiles/.
set -euo pipefail
. scripts/env.sh
BASE="$PWD/target/profiles"
LIB=release/libsharelink_bridge.so
VARIANTS=(now strip thin1 fat1 fat1s)
mkdir -p "$BASE" target/logs

build() { # build <variant> <lto> <codegen units> <strip> <level>
  echo "building $1"
  CARGO_TARGET_DIR="$BASE/$1" \
    CARGO_PROFILE_RELEASE_LTO="$2" \
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS="$3" \
    CARGO_PROFILE_RELEASE_STRIP="$4" \
    CARGO_PROFILE_RELEASE_OPT_LEVEL="$5" \
    cargo build --release --locked -p sharelink-bridge --lib \
    > "target/logs/profile-$1.log" 2>&1
  CARGO_TARGET_DIR="$BASE/$1" \
    CARGO_PROFILE_RELEASE_LTO="$2" \
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS="$3" \
    CARGO_PROFILE_RELEASE_STRIP="$4" \
    CARGO_PROFILE_RELEASE_OPT_LEVEL="$5" \
    cargo build --release --locked -p sharelink-net --example stages \
    >> "target/logs/profile-$1.log" 2>&1
}

case "$1" in
  build)
    build now thin 16 none 3
    build strip thin 16 symbols 3
    build thin1 thin 1 symbols 3
    build fat1 fat 1 symbols 3
    build fat1s fat 1 symbols s
    ;;
  size)
    for name in "${VARIANTS[@]}"; do
      file="$BASE/$name/$LIB"
      printf '%-6s %10d bytes, compressed %10d\n' "$name" \
        "$(stat -c %s "$file")" "$(gzip -9 -c "$file" | wc -c)"
    done
    ;;
  speed)
    MODE="${3:-local}"
    WORK="$BASE/work"
    LOG="target/logs/compare-profiles-$2-$MODE.log"
    rm -rf "$WORK"
    mkdir -p "$WORK"
    trap 'rm -rf "$WORK"' EXIT
    one() {
      "$BASE/$1/release/examples/stages" "$WORK" "$MODE" |
        awk -v name="$1" '/MB\/s/ { print name, $(NF - 1) }' >> "$LOG"
    }
    # Not counted: the first run fills the disk's cache.
    one now
    : > "$LOG"
    for pair in $(seq "${4:-24}"); do
      if [ $((pair % 2)) = 0 ]; then
        one now
        one "$2"
      else
        one "$2"
        one now
      fi
    done
    awk '
      { speed[$1 == "now" ? "now" : "new"] = $2; total[$1 == "now" ? "now" : "new"] += $2 }
      NR % 2 == 0 {
        change = log(speed["new"] / speed["now"])
        sum += change; squares += change * change; n++
      }
      END {
        mean = sum / n
        printf "now %.0f MB/s, new %.0f MB/s\n", total["now"] / n, total["new"] / n
        printf "new against now: %+.1f%%, give or take %.1f, in %d pairs\n", mean * 100,
          sqrt((squares / n - mean * mean) / (n - 1)) * 100, n
      }' "$LOG"
    ;;
esac
