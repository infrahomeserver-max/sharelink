#!/usr/bin/env bash
# Turn off Flutter and Dart usage reports for the project's toolchain.
# Run once after installing the toolchain. Usage: bash scripts/no-analytics.sh
set -eu
. scripts/env.sh
flutter --disable-analytics
flutter config --no-analytics
dart --disable-analytics
