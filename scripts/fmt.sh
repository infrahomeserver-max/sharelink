#!/usr/bin/env bash
# Format all Rust code. Usage, from the project folder: bash scripts/fmt.sh
set -eu
. scripts/env.sh
cargo fmt --all
