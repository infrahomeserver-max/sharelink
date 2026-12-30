#!/bin/bash
# Gives a build its version. CI runs this before building.
# Usage: build-version.sh                          writes the file build-version, which
#                                                  crates/sharelink-net/build.rs reads
#        build-version.sh check <file or folder>   checks that a finished build contains it
# The file has the version, a tab and the short commit. For the tag v0.1.1, the version is
# 0.1.1. Without a tag it is 0.1.1-dev. A file is used because Flutter hides unknown variables
# from the step that builds the Rust core.
set -euo pipefail
START="$PWD"
cd "$(dirname "$0")/.."

case "${1:-}" in
  '')
    if [ "${GITHUB_REF_TYPE:-}" = tag ]; then
      bash scripts/release.sh check "$GITHUB_REF_NAME"
      version=${GITHUB_REF_NAME#v}
    else
      version=$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml)-dev
    fi
    commit=$(git rev-parse --short=7 HEAD)
    printf '%s\t%s\n' "$version" "$commit" > build-version
    echo "Version $version, commit $commit"
    ;;
  check)
    IFS=$'\t' read -r version commit < build-version
    text="$version (build $commit)"
    cd "$START"
    if [ -z "$version" ] || [ -z "$commit" ] || [ ! -e "$2" ]; then
      echo "FAIL  no version, or no build at $2"
      exit 1
    fi
    if ! LC_ALL=C grep -raqF -- "$text" "$2"; then
      echo "FAIL  $2 does not contain \"$text\""
      exit 1
    fi
    # From scripts/ci-update-build.sh. It would get its updates from somewhere else.
    if LC_ALL=C grep -raqF -- "/sharelink-test-server" "$2"; then
      echo "FAIL  $2 was built for a test of the updates"
      exit 1
    fi
    echo "PASS  the build says $text"
    ;;
  *) echo "Usage: build-version.sh [check <file or folder>]"; exit 2 ;;
esac
