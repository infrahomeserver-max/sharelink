#!/usr/bin/env bash
# FOR THE OWNER ONLY, in their own terminal, with their own GitHub sign-in. Claude never runs this.
# Runs the failed jobs of the newest CI run again, but only if nothing of ours failed: they got no
# machine, or, on main, an outside server refused a download.
# Usage: bash scripts/owner-rerun.sh [version tag]    default: the newest commit on main
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=infrahomeserver-max/sharelink
if [ $# -gt 1 ]; then echo "Usage: owner-rerun.sh [version tag]" >&2; exit 2; fi
if [ $# = 1 ] && ! [[ "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then echo "\"$1\" is no version tag" >&2; exit 2; fi
if ! [ -t 0 ]; then echo "Refused: this needs a person at a terminal"; exit 1; fi

code=0
answer=$(bash scripts/ci-status.sh "$@") || code=$?
echo "$answer"
echo
id=$(sed -n 's|^Run: .*/actions/runs/\([0-9]*\)$|\1|p' <<< "$answer")
if ! [[ "$id" =~ ^[0-9]+$ ]]; then echo "Refused: no run was found"; exit 1; fi
ref=$(jq -r .head_branch "target/logs/ci/$id/run.json")

case $code in
  20) why="no job of ours failed, some got no machine" ;;
  21)
    if [ "$ref" != main ]; then
      echo "Refused: an outside server refused a download, but this run is for $ref. This script does that only for main."
      echo "Read the line marked \"Proof\". If it convinces you, use \"Re-run failed jobs\" on the page of the run."
      exit 1
    fi
    why="an outside server refused a download, see \"Proof\" above"
    ;;
  0) echo "Refused: the run is green"; exit 1 ;;
  10) echo "Refused: the run is not finished"; exit 1 ;;
  40) echo "Refused: a newer run replaced this one"; exit 1 ;;
  *) echo "Refused: something of ours failed, and running it again would only hide that"; exit 1 ;;
esac

echo "Reason: $why"
echo "This will run: gh run rerun $id -R $REPO --failed"
read -r -p 'Type "yes" to do it: ' reply
if [ "$reply" != yes ]; then echo "Nothing was done"; exit 1; fi
gh run rerun "$id" -R "$REPO" --failed
echo "Started. Now: bash scripts/ci-wait.sh ${1:-$(jq -r .head_sha "target/logs/ci/$id/run.json")}"
