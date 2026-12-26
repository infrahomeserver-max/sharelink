#!/usr/bin/env bash
# Run some of the app's tests. Usage, from the project folder:
#   bash scripts/app-test.sh "part of a test name"
#   bash scripts/app-test.sh "part of a test name" settings_test   in another file
# For everything, use scripts/app-check.sh.
set -eu
. scripts/env.sh
cd app
flutter test --no-pub "test/${2:-app_test}.dart" --plain-name "$1"
