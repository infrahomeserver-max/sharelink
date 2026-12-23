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
