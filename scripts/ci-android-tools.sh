#!/usr/bin/env bash
# Installs the Android tools on GitHub's machines, in the versions that our Flutter version uses.
set -euo pipefail
sdk="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
(yes || true) | "$sdk" --licenses > /dev/null
"$sdk" "platforms;android-36" "build-tools;36.0.0" "ndk;28.2.13676358" > /dev/null
