#!/usr/bin/env bash
# Run only the tests of the sender's pace, which takes seconds.
# Usage, from the project folder: bash scripts/pace-test.sh
# For everything, use scripts/check.sh.
set -eu
. scripts/env.sh
cargo test --locked -p sharelink-net --lib pace
