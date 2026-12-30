#!/usr/bin/env bash
# Lint the Windows-only code from Linux. It compiles the code but cannot run it: only CI does.
# Usage, from the project folder: bash scripts/windows-check.sh
set -u
. scripts/env.sh
LOG=target/logs/windows-check.log
mkdir -p target/logs
# A folder of its own, so that it can run next to other builds.
if cargo +stable clippy -p sharelink-seal --all-targets --locked --target x86_64-pc-windows-gnu \
  --target-dir target/windows-check -- -D warnings > "$LOG" 2>&1; then
  echo "PASS  Windows code compiles"
else
  echo "FAIL  Windows code, see $LOG"
  tail -n 60 "$LOG"
  exit 1
fi
# The rest of the core needs a C compiler for Windows. This file uses only the standard library.
if rustc +stable --edition 2024 --crate-type lib --test --emit metadata -D warnings \
  --target x86_64-pc-windows-gnu --out-dir target/windows-check \
  crates/sharelink-core/src/show.rs > "$LOG" 2>&1; then
  echo "PASS  show.rs compiles for Windows"
else
  echo "FAIL  show.rs, see $LOG"
  tail -n 60 "$LOG"
  exit 1
fi
# The part that replaces the app, and its test, with stand-ins for the crates they use.
OUT=target/windows-check
RUSTC=(rustc +stable --edition 2024 --emit metadata -D warnings --target x86_64-pc-windows-gnu --out-dir "$OUT" -L "$OUT")
if { "${RUSTC[@]}" --crate-type lib --crate-name sharelink_net scripts/windows-stub/net.rs &&
  "${RUSTC[@]}" --crate-type lib --crate-name sharelink_core --extern "sharelink_net=$OUT/libsharelink_net.rmeta" \
    scripts/windows-stub/core.rs &&
  "${RUSTC[@]}" --crate-type bin --crate-name install --extern "sharelink_core=$OUT/libsharelink_core.rmeta" \
    crates/sharelink-core/tests/install.rs; } > "$LOG" 2>&1; then
  echo "PASS  install.rs compiles for Windows"
else
  echo "FAIL  install.rs, see $LOG"
  tail -n 60 "$LOG"
  exit 1
fi
