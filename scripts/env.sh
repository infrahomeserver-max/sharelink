# Source this file to use the toolchains stored inside the project:
#   . scripts/env.sh
# Run it from the project folder.
SHARELINK_ROOT="$PWD"
export RUSTUP_HOME="$SHARELINK_ROOT/.toolchain/rustup"
export CARGO_HOME="$SHARELINK_ROOT/.toolchain/cargo"
export PUB_CACHE="$SHARELINK_ROOT/.toolchain/pub-cache"
export PATH="$CARGO_HOME/bin:$SHARELINK_ROOT/.toolchain/flutter-sdk/flutter/bin:$PATH"
# Stops Flutter from probing a cloud metadata address to detect build machines.
export BOT=false
# Keeps tool settings inside the project, and turns off usage reports.
export HOME="$SHARELINK_ROOT/.toolchain/home"
mkdir -p "$HOME"
