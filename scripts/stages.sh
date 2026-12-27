#!/usr/bin/env bash
# Measure each stage of a transfer by itself, and a simulated Wi-Fi link.
# Usage, from the project folder: bash scripts/stages.sh
#   bash scripts/stages.sh pauses   only links whose radio pauses, in about 20 seconds
# To compare with an earlier commit, use scripts/compare-pace.sh.
# Run nothing else meanwhile. The result is also in target/logs/stages.log.
set -euo pipefail
. scripts/env.sh
WORK=target/stages-work
mkdir -p target/logs
rm -rf "$WORK"
mkdir "$WORK"
trap 'rm -rf "$WORK"' EXIT
cargo build --release --locked -p sharelink-net --example stages
target/release/examples/stages "$PWD/$WORK" "$@" 2>&1 | tee target/logs/stages.log
