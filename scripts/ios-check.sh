#!/usr/bin/env bash
# Does the Rust core compile for iOS, and does the app build for the simulator?
# Nothing is signed. Needs a Mac with Xcode, so .github/workflows/ios.yml runs
# it. See docs/IOS.md.
# Usage, from the project folder, with cargo and flutter installed:
#   bash scripts/ios-check.sh core|app
set -euo pipefail

if [ "${CI:-}" != true ] || [ "$(uname)" != Darwin ]; then
  echo "FAIL  this changes files, so it runs only on GitHub's Macs"
  exit 1
fi

TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios)
# The oldest iOS that this Flutter version supports.
export IPHONEOS_DEPLOYMENT_TARGET=15.0

case "${1:-}" in
  core)
    # The version that the app is built with.
    version=$(awk -F '"' '/^channel/ { print $2 }' crates/sharelink-bridge/rust-toolchain.toml)
    rustup toolchain install "$version" --profile minimal
    failed=0
    for target in aarch64-apple-ios aarch64-apple-ios-sim; do
      rustup target add --toolchain "$version" "$target"
      if cargo "+$version" build --release --locked -p sharelink-bridge --target "$target"; then
        echo "PASS  the core compiles for $target"
      else
        echo "FAIL  the core does not compile for $target"
        failed=1
      fi
    done
    exit $failed
    ;;
  app)
    # The build hook refuses a system that is not in this list. The other builds
    # would download these targets for nothing, so they are only added here.
    file=crates/sharelink-bridge/rust-toolchain.toml
    grep -v '^]$' "$file" > "$RUNNER_TEMP/toolchain"
    for target in "${TARGETS[@]}"; do echo "    \"$target\"," >> "$RUNNER_TEMP/toolchain"; done
    echo "]" >> "$RUNNER_TEMP/toolchain"
    cp "$RUNNER_TEMP/toolchain" "$file"
    cat "$file"

    cd app
    # The iOS project is not in the repo yet. This is Flutter's own template.
    flutter create --platforms=ios --org dev.sharelink --project-name sharelink_app .
    flutter pub get --enforce-lockfile
    flutter build ios --simulator --debug --no-pub
    test -d build/ios/iphonesimulator/Runner.app
    find build/ios/iphonesimulator/Runner.app -maxdepth 3 -name '*sharelink_bridge*' | tee "$RUNNER_TEMP/core"
    if [ ! -s "$RUNNER_TEMP/core" ]; then echo "FAIL  the app has no Rust core"; exit 1; fi
    echo "PASS  the app builds for the simulator, with the Rust core"
    ;;
  *)
    echo "Usage: bash scripts/ios-check.sh core|app"
    exit 1
    ;;
esac
