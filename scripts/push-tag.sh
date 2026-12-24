#!/bin/bash
# Pushes one test tag, and nothing else. Usage: bash scripts/push-tag.sh v0.1.0-rc.1
if [ $# -ne 1 ]; then
  echo "Usage: push-tag.sh <tag>, such as v0.1.0-rc.1" >&2
  exit 2
fi
# The whole tag must fit. Git gives a meaning to some characters: v0.1.0-rc.1:main would push to the
# branch main.
n='(0|[1-9][0-9]*)'
if ! [[ "$1" =~ ^v$n\.$n\.$n-rc\.$n$ ]]; then
  echo "Refused: only test tags such as v0.1.0-rc.1" >&2
  exit 2
fi
git push origin "$1"
