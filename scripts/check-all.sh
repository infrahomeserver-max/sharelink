#!/usr/bin/env bash
# Everything to run before a commit: the same as scripts/app-check.sh and
# scripts/check.sh, but at the same time where they do not disturb each other.
# Usage, from the project folder: bash scripts/check-all.sh
set -u
FAILED=0
bash scripts/app-check.sh generate || FAILED=1
bash scripts/app-check.sh test & APP=$!
bash scripts/check.sh || FAILED=1
wait "$APP" || FAILED=1
[ $FAILED = 0 ] && echo "PASS  everything" || echo "FAIL  see above"
exit $FAILED
