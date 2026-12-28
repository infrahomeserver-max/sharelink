#!/usr/bin/env bash
# Builds the command-line tool of 0.1.5 from its tag, for scripts/old-version-test.sh.
# Everything stays in target/, and nothing is downloaded.
# Usage, from the project folder: bash scripts/old-version-build.sh
set -euo pipefail
. scripts/env.sh
SOURCE="$PWD/target/old-0.1.5"
if [ ! -d "$SOURCE" ]; then
  git archive --format=tar --prefix=old-0.1.5/ -o target/old-0.1.5.tar v0.1.5
  tar -xf target/old-0.1.5.tar -C target
fi
CARGO_TARGET_DIR="$PWD/target/old-build" cargo build --release --locked --offline \
  --manifest-path "$SOURCE/Cargo.toml" -p sharelink-cli
