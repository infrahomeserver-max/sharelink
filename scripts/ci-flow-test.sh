#!/usr/bin/env bash
# Tests ci-verdict.sh, ci-status.sh, ci-wait.sh, ship.sh and owner-rerun.sh with samples of real
# runs, stand-ins for gh and a repo of its own whose "GitHub" is a folder. Reaches no network.
# Works below target/ci-flow-test. Usage: bash scripts/ci-flow-test.sh
# On purpose: words that are split into arguments, code that the stand-ins run later, and functions
# that only "expect" calls.
# shellcheck disable=SC2016,SC2086,SC2317,SC2329
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
WORK="$ROOT/target/ci-flow-test"
SAMPLES="$WORK/samples"
FAILED=0
rm -rf "$WORK"
mkdir -p "$WORK/bin"
cp -r scripts/ci-samples "$SAMPLES"

# expect <exit code> <text in the output, or ""> <what it proves> <command...>
expect() {
  local want=$1 text=$2 what=$3 got=0
  shift 3
  "$@" > "$WORK/out" 2>&1 < /dev/null || got=$?
  if [ "$got" = "$want" ] && { [ -z "$text" ] || grep -qF -- "$text" "$WORK/out"; }; then echo "PASS  $what"; else
    echo "FAIL  $what: exit code $got instead of $want, or no \"$text\" in:"
    tail -n 40 "$WORK/out"
    FAILED=1
  fi
}
change() { # change <file> <jq program>
  jq "$2" "$1" > "$WORK/changed" && mv "$WORK/changed" "$1"
}
variant() { # variant <sample> <new name>
  cp -r "$SAMPLES/$1" "$SAMPLES/$2"
}
judge() { bash scripts/ci-verdict.sh "$SAMPLES/$1"; }

echo "== Verdicts"
expect 0 "GREEN  " "a green run" judge green
expect 0 "release-check.sh" "a green tag run, and what comes next" judge green-tag
expect 20 "NO-MACHINE  " "a run without a Mac" judge no-machine
expect 20 "Re-run failed jobs" "and what the owner does then" judge no-machine
expect 21 "INFRA-REFUSED  " "a refused download" judge refused
expect 21 "Received status code 429" "with the line that proves it" judge refused
expect 30 "REAL-FAILURE  " "a failed test" judge real-failure
expect 30 "in step: Start the app in an emulator" "with its step" judge real-failure
expect 30 'FAIL  the app pairs with this computer' "and its reason" judge real-failure
expect 30 "do not run it again" "which must not run again" judge real-failure
expect 30 "REAL-FAILURE  " "a run that a person cancelled is not excused" judge cancelled

variant cancelled superseded
jq '[{id: (.id + 1), html_url: "https://example.com/newer", created_at: .updated_at}]' "$SAMPLES/cancelled/run.json" > "$SAMPLES/superseded/newer.json"
expect 40 "https://example.com/newer" "a run that a newer push replaced" judge superseded
expect 40 "SUPERSEDED  " "is no failure" judge superseded

variant green running
change "$SAMPLES/running/run.json" '.status = "in_progress" | .conclusion = null'
expect 10 "RUNNING  " "a run that is not finished" judge running

echo "== What must not be excused"
variant no-machine mixed
change "$SAMPLES/mixed/jobs.json" '(.[] | select(.name | startswith("android"))) |= (.conclusion = "failure" | .steps[3].conclusion = "failure")'
expect 30 "REAL-FAILURE  " "a failure next to a missing machine" judge mixed
variant refused own-503
sed 's/Could not GET .*/FAIL  the server said 503 Service Unavailable, https:\/\/example.com/' scripts/ci-samples/refused/log-160113069349.txt > "$SAMPLES/own-503/log-160113069349.txt"
expect 30 "REAL-FAILURE  " "a failed check of ours that names a server's error" judge own-503
variant refused earlier-429
sed -e '/status code 429/d' -e '1a 2026-12-25T13:21:01.0Z curl: (22) The requested URL returned error: 429' scripts/ci-samples/refused/log-160113069349.txt > "$SAMPLES/earlier-429/log-160113069349.txt"
expect 30 "REAL-FAILURE  " "a refusal in an earlier step, which was got over" judge earlier-429
variant refused no-log
rm "$SAMPLES/no-log/log-160113069349.txt"
expect 30 "REAL-FAILURE  " "a failure without a log" judge no-log
variant no-machine stopped-early
change "$SAMPLES/stopped-early/jobs.json" '(.[] | select(.conclusion == "cancelled")) |= (.completed_at = .started_at)'
expect 30 "REAL-FAILURE  " "a job that was stopped at once" judge stopped-early
echo '[{"message": "The job was not acquired by Runner of type hosted even after multiple attempts"}]' |
  tee "$SAMPLES"/stopped-early/annotations-{160102095752,1}.json > /dev/null
expect 20 "NO-MACHINE  " "unless GitHub says that it had no machine" judge stopped-early
variant green no-mac
change "$SAMPLES/no-mac/jobs.json" '(.[] | select(.name | test("macos"))).conclusion = "skipped"'
expect 30 "REAL-FAILURE  " "a green run without macOS" judge no-mac
variant green-tag no-release
change "$SAMPLES/no-release/jobs.json" '(.[] | select(.name == "release")).conclusion = "skipped"'
expect 30 "REAL-FAILURE  " "a green tag run that published nothing" judge no-release
variant refused refused-tag
change "$SAMPLES/refused-tag/run.json" '.head_branch = "v9.9.9"'
expect 21 "The owner judges that line" "a refused download for a tag is left to the owner" judge refused-tag
variant real-failure failed-tag
change "$SAMPLES/failed-tag/run.json" '.head_branch = "v9.9.9"'
expect 30 "next patch version" "a failed tag run needs the next patch" judge failed-tag
expect 2 "" "a folder without a run" judge nothing

echo "== ci-status.sh"
# Answers like gh, from the sample in $CASE. Notes what it was asked.
cat > "$WORK/bin/gh" << 'EOF'
#!/usr/bin/env bash
echo "${*//$'\n'/ }" >> "$WORK/gh-calls"
[ "$1" = api ] || exit 0
S="$WORK/samples/$CASE"
case "$2" in
  */commits/*) jq '{sha: .head_sha}' "$S/run.json" ;;
  */runs\?*) jq -s '{workflow_runs: (if env.CASE == "none" then [] else . + (.[0] | [.id -= 1]) end)}' "$S/run.json" ;;
  */jobs\?*) jq '{jobs: .}' "$S/jobs.json" ;;
  */annotations) id=${2%/annotations}; cat "$S/annotations-${id##*/}.json" 2> /dev/null || echo '[]' ;;
  */logs) id=${2%/logs}; cat "$S/log-${id##*/}.txt" ;;
  *) cat "$S/run.json" ;;
esac > "$WORK/raw"
if [ "${3:-}" = --jq ]; then jq -r "$4" "$WORK/raw"; else cat "$WORK/raw"; fi
EOF
chmod +x "$WORK/bin/gh"
export WORK PATH="$WORK/bin:$PATH"
PROJECT="$WORK/project"
mkdir -p "$PROJECT/scripts" "$PROJECT/app/android/app" "$PROJECT/docs"
cp scripts/{ci-verdict,ci-status,ci-wait,ship,owner-rerun,release,push,push-tag,fetch}.sh "$PROJECT/scripts/"
cd "$PROJECT" || exit 1

status() { CASE=$1 bash scripts/ci-status.sh "${@:2}"; }
expect 0 "GREEN  " "the newest commit on main" status green
expect 20 "NO-MACHINE  " "a commit" status no-machine addec28
expect 30 "Full log: target/logs/ci/52056637712/log-" "the log of a failure is saved" status real-failure
expect 21 "status code 429" "a refused download" status refused
expect 0 "GREEN  " "a tag" status green-tag v0.1.2
expect 0 "branch=v0.1.2&event=push" "for which only its own run counts" cat "$WORK/gh-calls"
cp -r "$SAMPLES/green" "$SAMPLES/none"
expect 3 "NO-RUN  " "a commit without a run" status none
for bad in "main..x" "../x" "v1.2.3-rc.1" "--force" "a b"; do
  expect 2 "" "\"$bad\" is refused" status green "$bad"
done
if grep -vE '^api ' "$WORK/gh-calls"; then echo "FAIL  it did more than read"; FAILED=1; else echo "PASS  it only reads"; fi

echo "== ci-wait.sh"
# Only here: no real waiting. Each call of ci-status.sh takes the next line of "answers".
printf '#!/bin/bash\n' > "$WORK/bin/sleep"
chmod +x "$WORK/bin/sleep"
mv scripts/ci-status.sh "$WORK/ci-status.sh"
cat > scripts/ci-status.sh << 'EOF'
echo "$*" >> "$WORK/asked"
code=$(head -n 1 "$WORK/answers")
if [ "$(wc -l < "$WORK/answers")" -gt 1 ]; then tail -n +2 "$WORK/answers" > "$WORK/rest"; mv "$WORK/rest" "$WORK/answers"; fi
echo "ANSWER-$code  a sample"
exit "$code"
EOF
wait_for() { # wait_for <codes, one after the other> [arguments]
  printf '%s\n' $1 > "$WORK/answers"
  : > "$WORK/asked"
  bash scripts/ci-wait.sh "${@:2}"
}
expect 0 "ANSWER-0" "it waits for the end of a run" wait_for "3 10 10 0"
expect 0 "" "and asked 4 times" test "$(wc -l < "$WORK/asked")" = 4
for code in 20 21 30 40; do expect $code "ANSWER-$code" "and passes on the code $code" wait_for "10 $code"; done
expect 0 "ANSWER-0" "a network problem in between does not stop it" wait_for "10 1 10 0"
expect 0 "ANSWER-0" "nor does one much later" wait_for "10 10 10 10 10 10 10 1 1 10 1 0"
expect 1 "ANSWER-1" "but it does not wait for a GitHub that stays away" wait_for "10 1"
expect 0 "" "and gives up after 5 errors in a row" test "$(wc -l < "$WORK/asked")" = 6
expect 10 "The 7 minutes are over" "it gives up when the time is over" wait_for 10 abcdef1 7
expect 0 "" "after asking 8 times" test "$(wc -l < "$WORK/asked")" = 8
expect 0 "" "about the right commit" grep -qx abcdef1 "$WORK/asked"
expect 3 "ANSWER-3" "it does not wait for a run that never comes" wait_for 3
for bad in 61 0 100 x -1; do expect 2 "Usage" "$bad minutes are refused" wait_for 0 main "$bad"; done

echo "== ship.sh"
VERSION=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$ROOT/Cargo.toml")
TAG="v$VERSION"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
cp "$ROOT/Cargo.toml" .
cp "$ROOT/app/pubspec.yaml" app/
cp "$ROOT/app/android/app/build.gradle.kts" app/android/app/
cp "$ROOT/docs/android-signing-cert.txt" docs/
printf '# Changelog\n\n## %s (2026-01-01)\n\n- This one\n' "$VERSION" > CHANGELOG.md
echo 'target/' > .gitignore
echo 'echo "checked"; exit "$(cat "$WORK/check-code")"' > scripts/check.sh
cat > scripts/release-check.sh << 'EOF'
printf "Newest release: %s\nDraft: false\nPre-release: false\n" "$(cat "$WORK/published")"
exit "$(cat "$WORK/release-code")"
EOF
echo 0 > "$WORK/check-code"
echo 0 > "$WORK/release-code"
echo "$TAG" > "$WORK/published"
git init -q --bare -b main "$WORK/github.git"
git init -q -b main .
git remote add origin "$WORK/github.git"
git add .
git commit -q -m "First"
git push -q origin main
ship() { # ship <answers of CI> <arguments of ship.sh>
  printf '%s\n' $1 > "$WORK/answers"
  bash scripts/ship.sh "${@:2}"
}
commit() { echo "$1" >> notes; git add notes; git commit -q -m "$1"; }

for bad in "" "all" "check now" "push --force" "release" "release $VERSION" "release $TAG-rc.1" "release $TAG --force"; do
  # shellcheck disable=SC2086
  expect 2 "Usage" "\"$bad\" is refused" ship 0 $bad
done
commit "Second"
expect 0 "Second" "check shows what would be pushed" ship 0 check
expect 0 "" "and pushes nothing" test "$(git rev-parse origin/main)" != "$(git rev-parse HEAD)"
touch .bashrc .mcp.json
mkdir -p .claude && touch .claude/commands
expect 0 "PASS  nothing is left" "the sandbox's empty files do not matter" ship 0 check
touch secret
expect 1 "not committed" "check refuses an unknown file" ship 0 check
expect 1 "not committed" "push too" ship 0 push
expect 1 "not committed" "release too" ship 0 release "$TAG"
rm secret
echo x >> CHANGELOG.md
expect 1 "not committed" "and a changed one" ship 0 release "$TAG"
git checkout -q CHANGELOG.md
echo 1 > "$WORK/check-code"
expect 1 "the checks failed" "push stops after a failed check" ship 0 push
echo 0 > "$WORK/check-code"
expect 1 "not the same commit" "release refuses a commit that is not on GitHub" ship 0 release "$TAG"
expect 0 "PASS  pushed" "push pushes" ship "10 0" push
expect 0 "" "to GitHub" test "$(git -C "$WORK/github.git" rev-parse main)" = "$(git rev-parse HEAD)"
expect 0 "" "and waits for this commit" grep -qx "$(git rev-parse HEAD)" "$WORK/asked"
expect 1 "nothing to push" "push without a new commit" ship 0 push
commit "Third"
expect 30 "ANSWER-30" "push tells that CI failed" ship 30 push
git clone -q "$WORK/github.git" "$WORK/other"
git -C "$WORK/other" commit -q --allow-empty -m "Elsewhere"
git -C "$WORK/other" push -q origin main
commit "Fourth"
expect 1 "missing here" "push refuses if GitHub has other commits" ship 0 push
git reset -q --hard origin/main

echo "== ship.sh release"
none() { test -z "$(git tag)$(git -C "$WORK/github.git" tag)"; }
for code in 3 10 20 21 30 40; do expect 1 "CI is not green" "refused while CI says $code" ship $code release "$TAG"; done
expect 1 "the version numbers do not fit" "refused for another version" ship 0 release v9.9.9
sed "s/^version: .*/version: 9.9.9+1/" "$ROOT/app/pubspec.yaml" > app/pubspec.yaml
git commit -q -a -m "Other version" && git push -q origin main
expect 1 "the version numbers do not fit" "refused if the app has another version" ship 0 release "$TAG"
git revert --no-edit HEAD > /dev/null && git push -q origin main
sed "s/versionName = .*/versionName = \"9.9.9\"/" "$ROOT/app/android/app/build.gradle.kts" > app/android/app/build.gradle.kts
git commit -q -a -m "Android version" && git push -q origin main
expect 1 "version name of its own" "refused if Android has" ship 0 release "$TAG"
git revert --no-edit HEAD > /dev/null && git push -q origin main
printf '# Changelog\n\n## Unreleased\n\n- This one\n' > CHANGELOG.md
git commit -q -a -m "No heading" && git push -q origin main
expect 1 "no heading" "refused without a heading in the changelog" ship 0 release "$TAG"
git revert --no-edit HEAD > /dev/null && git push -q origin main
git rm -q docs/android-signing-cert.txt
git commit -q -m "No certificate" && git push -q origin main
expect 1 "no fingerprint" "refused without the certificate" ship 0 release "$TAG"
git revert --no-edit HEAD > /dev/null && git push -q origin main
git checkout -q -b other
expect 1 "not main" "refused on another branch" ship 0 release "$TAG"
git checkout -q main
expect 0 "" "none of these made a tag" none

git tag "$TAG"
expect 1 "exists here" "refused if the tag exists here" ship 0 release "$TAG"
git push -q origin "$TAG" && git tag -d "$TAG" > /dev/null
# "git fetch" may bring the tag along, so either answer is right.
expect 1 "A used number is never used again" "refused if it exists on GitHub" ship 0 release "$TAG"
git -C "$WORK/github.git" tag -d "$TAG" > /dev/null
git tag -d "$TAG" > /dev/null 2>&1
git remote set-url origin "$WORK/nowhere.git"
expect 1 "cannot be reached" "refused without GitHub" ship 0 release "$TAG"
git remote set-url origin "$WORK/github.git"

: > "$WORK/asked"
expect 0 "Published: yes, $TAG" "a release" ship "0 3 10 0" release "$TAG"
expect 0 "" "tags the newest commit" test "$(git -C "$WORK/github.git" rev-parse "$TAG")" = "$(git rev-parse HEAD)"
expect 0 "" "and waits for the run of the tag" test "$(tail -n 1 "$WORK/asked")" = "$TAG"
expect 1 "exists here" "but only once" ship 0 release "$TAG"
again() { git tag -d "$TAG" > /dev/null; git -C "$WORK/github.git" tag -d "$TAG" > /dev/null; }
again
expect 30 "NOT published" "a failed tag run" ship "0 30" release "$TAG"
again
echo v0.0.1 > "$WORK/published"
expect 1 "not the newest published release" "a release that GitHub does not show" ship "0 0" release "$TAG"
again
echo "$TAG" > "$WORK/published"
echo 1 > "$WORK/release-code"
expect 1 "did not pass" "a release with wrong files" ship "0 0" release "$TAG"

echo "== owner-rerun.sh"
cp "$WORK/ci-status.sh" scripts/ci-status.sh
expect 1 "needs a person" "refused without a terminal" env CASE=no-machine bash scripts/owner-rerun.sh
if command -v script > /dev/null; then
  rerun() { # rerun <sample> <what the owner types> [tag]
    echo "$2" | CASE=$1 script -qec "bash scripts/owner-rerun.sh ${3:-}" /dev/null
  }
  expect 1 "Refused: something of ours failed" "refused after a real failure" rerun real-failure yes
  expect 1 "Refused: the run is green" "refused for a green run" rerun green yes
  expect 1 "Refused: the run is not finished" "refused for an unfinished run" rerun running yes
  expect 1 "only for main" "refused for a tag with a refused download" rerun refused-tag yes v9.9.9
  expect 1 "Nothing was done" "nothing without a yes" rerun no-machine y
  expect 1 "" "none of these started anything" grep '^run ' "$WORK/gh-calls"
  expect 0 "Started" "the owner's yes" rerun no-machine yes
  expect 0 "" "runs the failed jobs only" grep -qx "run rerun 51787863657 -R infrahomeserver-max/sharelink --failed" "$WORK/gh-calls"
  expect 0 "Started" "and after a refused download on main" rerun refused yes
else
  echo "SKIP  the questions of owner-rerun.sh, since there is no \"script\" to imitate a terminal"
fi

cd "$ROOT" || exit 1
echo "== Style"
NEW=(scripts/ci-verdict.sh scripts/ci-status.sh scripts/ci-wait.sh scripts/ship.sh scripts/owner-rerun.sh scripts/ci-flow-test.sh)
for file in "${NEW[@]}"; do expect 0 "" "$file has valid syntax" bash -n "$file"; done
if command -v shellcheck > /dev/null; then
  expect 0 "" "shellcheck finds nothing" shellcheck "${NEW[@]}"
else
  echo "SKIP  shellcheck is not installed"
fi
exit $FAILED
