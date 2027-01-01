#!/usr/bin/env bash
# Runs the unit tests inside sharelink-net, or those with a part of a name.
# Usage, from the project folder: bash scripts/net-test.sh [part of a test name]
set -eu
. scripts/env.sh
cargo test --locked -p sharelink-net --lib -- "${1:-}"
