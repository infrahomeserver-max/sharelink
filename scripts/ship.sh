#!/usr/bin/env bash
# Checks, pushes and releases, each with one command. The whole flow is in docs/RELEASING.md.
# Usage: bash scripts/ship.sh check              tests, and shows what would be pushed
#        bash scripts/ship.sh push               the same, then pushes main and waits for CI
#        bash scripts/ship.sh release vX.Y.Z     tags a green main, and checks what is published
# "release" is only for when the owner has typed "release" in the session. No script can check
# that, so it stays a rule. Never forces, never deletes or moves a tag, never edits a release.
# "push" and "release" need the network and the owner's sign-ins, so they do not work in the sandbox.
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
  echo "Usage: ship.sh check | push | release vX.Y.Z" >&2
  exit 2
}
stop() {
  echo "STOP  $1"
  exit 1
}

# The sandbox shows these names as empty files. They are never committed.
PLACEHOLDERS='^\?\? (\.bash_profile|\.bashrc|\.gitconfig|\.gitmodules|\.idea/?|\.mcp\.json|\.profile|\.ripgreprc|\.vscode/?|\.zprofile|\.zshrc|\.claude/.*)$'

clean() {
  local branch changes
  branch=$(git symbolic-ref --short -q HEAD || true)
  if [ "$branch" != main ]; then stop "this is ${branch:-no branch}, not main"; fi
  changes=$(git status --porcelain | grep -vE "$PLACEHOLDERS" || true)
  if [ -n "$changes" ]; then
    echo "$changes"
    stop "these changes are not committed"
  fi
  echo "PASS  nothing is left to commit"
}

check() {
  clean
  bash scripts/check.sh || stop "the checks failed"
  # A formatter or generator in the checks must not have changed anything.
  (clean > /dev/null) || stop "the checks changed files, see git status"
  local commits
  commits=$(git log origin/main..HEAD --oneline)
  echo "To be pushed:"
  echo "${commits:-  nothing, main is already on GitHub}"
}

push() {
  check
  if [ -z "$(git log origin/main..HEAD --oneline)" ]; then stop "there is nothing to push"; fi
  bash scripts/fetch.sh || stop "GitHub cannot be reached"
  if ! git merge-base --is-ancestor origin/main HEAD; then
    stop "main on GitHub has commits that are missing here. The owner decides what to do"
  fi
  bash scripts/push.sh || stop "the push did not work. The owner can run: git push origin main"
  bash scripts/fetch.sh || stop "pushed, but GitHub cannot be reached to check it"
  local head
  head=$(git rev-parse HEAD)
  if [ "$(git rev-parse origin/main)" != "$head" ]; then stop "GitHub does not have this commit"; fi
  echo "PASS  pushed $(git log -1 --format='%h %s')"
  exec bash scripts/ci-wait.sh "$head"
}

release() {
  local tag=$1 version head remote code
  local n='(0|[1-9][0-9]*)'
  if ! [[ "$tag" =~ ^v$n\.$n\.$n$ ]]; then usage; fi
  version=${tag#v}
  clean
  bash scripts/fetch.sh || stop "GitHub cannot be reached"

  if git rev-parse -q --verify "refs/tags/$tag" > /dev/null; then
    stop "the tag $tag exists here. A used number is never used again"
  fi
  remote=$(git ls-remote --tags origin "refs/tags/$tag") || stop "GitHub does not say which tags exist"
  if [ -n "$remote" ]; then stop "the tag $tag exists on GitHub. A used number is never used again"; fi
  echo "PASS  $tag is not used yet"

  # Cargo.toml and app/pubspec.yaml. Android takes its version name from the latter.
  bash scripts/release.sh check "$tag" || stop "the version numbers do not fit"
  if ! grep -qE '^ *versionName = flutter\.versionName$' app/android/app/build.gradle.kts; then
    stop "Android has a version name of its own, in app/android/app/build.gradle.kts"
  fi
  if ! grep -qE "^## ${version//./\\.}( |$)" CHANGELOG.md; then stop "CHANGELOG.md has no heading for $version"; fi
  bash scripts/release.sh notes "$tag" > /dev/null || stop "CHANGELOG.md says nothing about $version"
  if ! grep -qE '^[0-9a-f]{64}$' docs/android-signing-cert.txt; then stop "docs/android-signing-cert.txt has no fingerprint"; fi
  echo "PASS  Android, the changelog and the signing certificate fit"

  head=$(git rev-parse HEAD)
  if [ "$(git rev-parse origin/main)" != "$head" ]; then stop "main here and main on GitHub are not the same commit"; fi
  echo "PASS  main is on GitHub, at $(git log -1 --format='%h %s')"
  code=0
  bash scripts/ci-status.sh "$head" || code=$?
  if [ $code != 0 ]; then stop "CI is not green for this commit"; fi

  git tag "$tag" "$head"
  bash scripts/push-tag.sh "$tag" || stop "the tag is only here, not on GitHub. The owner decides what to do with it"
  echo "PASS  pushed the tag $tag"

  code=0
  bash scripts/ci-wait.sh "$tag" 60 || code=$?
  if [ $code != 0 ]; then
    echo "== $tag is NOT published, as far as is known. See the next step above."
    if [ $code = 10 ]; then echo "Later: bash scripts/ci-wait.sh $tag 60, and once it is green: bash scripts/release-check.sh"; fi
    exit $code
  fi

  mkdir -p target/logs
  code=0
  bash scripts/release-check.sh > target/logs/release-check.log 2>&1 || code=$?
  cat target/logs/release-check.log
  # It looks at the newest release, whichever that is.
  if ! grep -qx "Newest release: $tag" target/logs/release-check.log || ! grep -qx "Draft: false" target/logs/release-check.log ||
    ! grep -qx "Pre-release: false" target/logs/release-check.log; then
    stop "the tag run is green, but $tag is not the newest published release"
  fi
  if [ $code != 0 ]; then stop "$tag is published, but its files did not pass. The owner can mark it as a pre-release"; fi
  echo "== Summary"
  echo "Published: yes, $tag"
  echo "Files and checksums: all listed above, and they match SHA256SUMS"
  echo "Signing: the APK has the release key"
  echo "To test, by the owner:"
  echo "  1. The install commands from the README. They must name $tag."
  echo "  2. The APK installed over the version before. The paired devices must still be there."
  echo "  3. A transfer in each direction between the computer and the phone."
}

case "${1:-} $#" in
  'check 1') check ;;
  'push 1') push ;;
  'release 2') release "$2" ;;
  *) usage ;;
esac
