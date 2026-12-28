#!/usr/bin/env bash
# Leaves only the compiled libraries in the build folders, before CI puts them into its cache. What
# our own code was compiled to is new in each run, and would more than double the size.
# Works in the current folder, and only on GitHub's machines, since it deletes builds.
# Usage, from the project folder: bash scripts/ci-cache-trim.sh
set -euo pipefail
# The second check is for a computer where somebody works: only there, tools are in .toolchain.
if [ "${GITHUB_ACTIONS:-}" != true ] || [ -e .toolchain ]; then echo "FAIL  this is only for CI"; exit 1; fi

shopt -s nullglob
# The last one is where the app's Rust core is built on Windows.
for folder in target app/.dart_tool/hooks_runner/shared/*/build/*/target \
  "$HOME"/AppData/Local/Temp/frb_native_assets_*/*/target; do
  # Only what cargo makes: target/debug, or target/<system>/release. Nothing else in "target".
  for build in "$folder"/{debug,release} "$folder"/*/{debug,release}; do
    if [ ! -d "$build/build" ]; then continue; fi
    before=$(du -sm "$build" | cut -f 1)
    rm -rf "$build"/build/sharelink* "$build/incremental" "$build/examples"
    rm -f "$build"/sharelink* "$build"/libsharelink*
    echo "$build: $before MB, now $(du -sm "$build" | cut -f 1) MB"
  done
done
