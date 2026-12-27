#!/usr/bin/env bash
# Does the working tree send slower than an earlier commit on a fast link?
# Uses two devices on this computer.
# Usage, from the project folder:
#   bash scripts/compare-speed.sh build <commit>         once, unpacks that commit
#   bash scripts/compare-pace.sh local|files [pairs, 24]
# "local" uses no files, so the disk adds no noise. "files" is a whole transfer.
# A computer's speed drifts, so each run is compared only with the one next to
# it. Takes about two minutes. Run nothing else meanwhile.
# The result is also in target/logs/compare-pace-*.log.
set -euo pipefail
. scripts/env.sh
MODE="$1"
OLD="$PWD/target/compare"
LOG="target/logs/compare-pace-$MODE.log"
WORK="$PWD/target/compare-pace-work"
rm -rf "$WORK"
mkdir -p target/logs "$WORK"
trap 'rm -rf "$WORK"' EXIT
# The same measurement for both.
cp crates/sharelink-net/examples/stages.rs "$OLD/source/crates/sharelink-net/examples/stages.rs"
cargo build --release --locked -p sharelink-net --example stages
(cd "$OLD/source" && CARGO_TARGET_DIR="$OLD/target" \
  cargo build --release --locked -p sharelink-net --example stages)

one() { # one <name> <program>
  "$2" "$WORK" "$MODE" | awk -v name="$1" '{ print name, $0 }' >> "$LOG"
}

# Not counted: the first run writes the file and fills the disk's cache.
: > "$LOG"
one old "$OLD/target/release/examples/stages"
: > "$LOG"
for pair in $(seq "${2:-24}"); do
  if [ $((pair % 2)) = 0 ]; then
    one old "$OLD/target/release/examples/stages"
    one new target/release/examples/stages
  else
    one new target/release/examples/stages
    one old "$OLD/target/release/examples/stages"
  fi
done
# The middle pair says more than the average, which a single bad run can move.
awk '/MB\/s/ { speed[$1] = $(NF - 1); if (++n % 2 == 0) print (speed["new"] / speed["old"] - 1) * 100 }' "$LOG" |
  sort -g | awk '
    { change[NR] = $1 }
    END {
      middle = NR % 2 ? change[(NR + 1) / 2] : (change[NR / 2] + change[NR / 2 + 1]) / 2
      printf "median of %d pairs: %+.1f%%, half of them between %+.1f%% and %+.1f%%\n", NR, middle,
        change[int(NR / 4) + 1], change[NR - int(NR / 4)]
    }'
awk '
  /MB\/s/ {
    speed[$1] = $(NF - 1); total[$1] += $(NF - 1)
    if (++runs % 2 == 0) {
      change = log(speed["new"] / speed["old"])
      sum += change; squares += change * change; n++
      if (change < 0) slower++
    }
  }
  /counted as lost/ { lost[$1] += $2; if ($2 == 0) clean[$1]++ }
  END {
    mean = sum / n
    error = sqrt((squares / n - mean * mean) / (n - 1))
    printf "old %.0f MB/s, new %.0f MB/s\n", total["old"] / n, total["new"] / n
    printf "new against old: %+.1f%%, give or take %.1f, slower in %d of %d pairs\n", mean * 100, error * 100, slower, n
    printf "runs without loss: old %d, new %d. Packets lost: old %d, new %d\n", clean["old"], clean["new"], lost["old"], lost["new"]
  }' "$LOG"
