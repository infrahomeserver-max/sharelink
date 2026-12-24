#!/usr/bin/env bash
# Checks the licenses, advisories and sources of all dependencies.
# Usage, from the project folder: bash scripts/deny.sh
set -eu
. scripts/env.sh
cargo deny --locked check
