#!/usr/bin/env bash
# Build the release command-line tool. Usage: bash scripts/build-cli.sh
set -eu
. scripts/env.sh
cargo build --release -p sharelink-cli
