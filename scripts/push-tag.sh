#!/bin/bash
# Pushes one version tag, and nothing else. Usage: bash scripts/push-tag.sh v0.1.1
if [ $# -ne 1 ]; then
  echo "Usage: push-tag.sh <tag>, such as v0.1.1" >&2
  exit 2
fi
# The whole tag must fit. Git gives a meaning to some characters: v0.1.1:main would push to the
# branch main.
n='(0|[1-9][0-9]*)'
if ! [[ "$1" =~ ^v$n\.$n\.$n$ ]]; then
  echo "Refused: only tags such as v0.1.1" >&2
  exit 2
fi
git push origin "refs/tags/$1"
