#!/usr/bin/env bash
# Run some of the Rust tests. Usage, from the project folder:
#   bash scripts/rust-test.sh <test program> "part of a test name"
# For everything, use scripts/check.sh.
set -eu
. scripts/env.sh
cargo test --workspace --locked --test "$1" -- "$2"
