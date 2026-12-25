#!/usr/bin/env bash
# Show the newest release, and check its files against its SHA256SUMS. Changes nothing on GitHub.
# Needs a signed-in gh, so it does not work in the sandbox. Drafts are seen only if that sign-in may
# write to the repo. Usage, from the project folder: bash scripts/release-check.sh
set -euo pipefail
REPO=infrahomeserver-max/sharelink
OUT=target/release-check
if [ $# -ne 0 ]; then echo "release-check.sh takes no arguments" >&2; exit 2; fi

IFS=$'\t' read -r tag draft pre published <<< "$(gh api "repos/$REPO/releases?per_page=1" \
  --jq '.[] | [.tag_name, .draft, .prerelease, .published_at // "never"] | @tsv')"
if [ -z "$tag" ]; then echo "no release found"; exit 1; fi
if ! [[ "$tag" =~ ^v[A-Za-z0-9.-]+$ ]]; then echo "FAIL  the newest release has a strange tag"; exit 1; fi
# GitHub answers with an error if every release is a draft or a pre-release.
latest=$(gh api "repos/$REPO/releases/latest" --jq .tag_name 2> /dev/null) || latest=none

echo "Newest release: $tag"
echo "Draft: $draft"
echo "Pre-release: $pre"
echo "Published: $published"
echo "GitHub's \"latest\": $latest"

rm -rf "$OUT"
mkdir -p "$OUT"
gh release download "$tag" -R "$REPO" --dir "$OUT"
cd "$OUT"
echo "Files, with their size in bytes:"
find . -type f -printf '  %f  %s\n' | sort
if [ ! -f SHA256SUMS ]; then echo "FAIL  there is no SHA256SUMS"; exit 1; fi

# Names first: every file must be listed, and nothing else.
files=$(find . -type f ! -name SHA256SUMS -printf '%f\n' | LC_ALL=C sort)
listed=$(awk '{ print $2 }' SHA256SUMS | LC_ALL=C sort)
if [ "$files" != "$listed" ]; then echo "FAIL  SHA256SUMS does not list exactly these files"; exit 1; fi
if ! sha256sum --strict -c SHA256SUMS; then echo "FAIL  SHA256SUMS does not match"; exit 1; fi
echo "PASS  SHA256SUMS matches all files"
