#!/usr/bin/env bash
# Deletes target/debug, where cargo keeps old test builds forever. Nothing else is touched.
# Usage, from the project folder: bash scripts/clean-target.sh
# The next full build then takes a few minutes. Do not run it during a build.
set -eu
[ -f Cargo.toml ] && [ -d crates/sharelink-core ] || { echo "Run this from the project folder."; exit 1; }
[ ! -L target ] && [ ! -L target/debug ] || { echo "target leads to another folder. Nothing was deleted."; exit 1; }
[ -d target/debug ] || { echo "There is no target/debug."; exit 0; }
SIZE="$(du -sm target/debug | cut -f 1)"
rm -rf target/debug
echo "Deleted target/debug, $SIZE MB."
