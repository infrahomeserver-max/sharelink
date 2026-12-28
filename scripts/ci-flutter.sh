#!/usr/bin/env bash
# Installs Flutter on GitHub's machines, for the steps after this one.
# Needs FLUTTER_VERSION and FLUTTER_COMMIT, which the job sets.
set -euo pipefail
RETRY="$(dirname "$0")/ci-retry.sh"
FLUTTER="$RUNNER_TEMP/flutter"

# git deletes what it has downloaded when it fails, so a second try starts anew.
bash "$RETRY" git clone --quiet --depth 1 --branch "$FLUTTER_VERSION" https://github.com/flutter/flutter.git "$FLUTTER"
# A tag can be moved.
if [ "$(git -C "$FLUTTER" rev-parse HEAD)" != "$FLUTTER_COMMIT" ]; then
  echo "FAIL  Flutter $FLUTTER_VERSION is not the commit $FLUTTER_COMMIT"
  exit 1
fi
echo "$FLUTTER/bin" >> "$GITHUB_PATH"
# The first start downloads Dart.
bash "$RETRY" "$FLUTTER/bin/flutter" --disable-analytics
