# Releasing

## Rules

- A tag is `vMAJOR.MINOR.PATCH`, such as `v0.1.1`, with nothing after it. Each release raises the last number by 1, or the middle one by 1 with the last one back at 0, as from `v0.1.6` to `v0.2.0`. The older `-test` and `-rc` tags stay as they are.
- Only a pushed tag publishes. A push to `main` never does. A manual run of the workflow builds, tests and packs everything, but publishes nothing.
- Test builds are the artifacts of any CI run, not tags.
- **A pushed tag is never deleted or moved.** Whatever goes wrong, the fix is the next patch.

## Who does what

| Who | What |
|---|---|
| Claude, at any time | Checks, pushes to `main`, waits for CI |
| Claude, only after the owner says "release" | The version commit and `ship.sh release` |
| The owner | Runs failed jobs again, marks, edits, deletes or publishes releases on GitHub, holds the signing key |

Nobody but the owner runs, cancels or deletes a CI run. No script can check that the owner said "release", so that stays a rule.

## Order

0. **Pictures,** if the look has changed: `bash scripts/screenshots.sh`, then `bash scripts/readme-images.sh`. The README and the release page use them.
1. **Check.** Everything for the release is committed, and `CHANGELOG.md` lists it under "Unreleased". After a change to the app, also run `bash scripts/app-check.sh`.

   ```bash
   bash scripts/ship.sh check
   ```

   It refuses files that are not committed, runs `scripts/check.sh`, and lists the commits to be pushed.

2. **Read what will be pushed** for anything private, since the repository is public.
3. **Push and wait.** This checks again, pushes `main`, waits for CI and prints the verdict:

   ```bash
   bash scripts/ship.sh push
   ```

4. **Act on the [verdict](#verdicts).** Go on only after `GREEN`.
5. **Version commit,** after the owner says "release". Set the version, read the diff, and commit these four files alone. Then push as in step 3, and wait for `GREEN` again:

   ```bash
   bash scripts/bump-version.sh 0.1.5
   git diff
   git add Cargo.toml Cargo.lock app/pubspec.yaml CHANGELOG.md
   git commit -m "Release 0.1.5"
   bash scripts/ship.sh push
   ```

6. **Tag and publish:**

   ```bash
   bash scripts/ship.sh release v0.1.5
   ```

   It stops unless the tag is unused, all version numbers and the changelog fit, `main` is the same here and on GitHub, and CI is `GREEN` for exactly this commit. Then it pushes the tag, waits for the tag run, and checks the release with `scripts/release-check.sh`.

7. **What the tag run does.** It checks that the tag fits both version numbers, that `CHANGELOG.md` has a section for it, and that the commit is on `main`. It then builds and tests every platform, packs the files, writes `SHA256SUMS`, verifies it, checks that the APK is signed with the release key, and publishes a normal release. If anything fails, nothing is published.
8. **The end** is a summary that says `Published: yes`. `scripts/release-check.sh` must have said `Draft: false`, `Pre-release: false`, named the new version as GitHub's "latest", and shown `PASS` for both the checksums and the signing key.
9. **Test the installers** on real computers with the commands from the README. They must name the new version. On Android, install the APK over the version before, and check that the paired devices are still there.

Each step can also be done alone: `scripts/push.sh`, `scripts/ci-wait.sh`, `scripts/push-tag.sh` and `scripts/release-check.sh` are what `ship.sh` uses.

## Verdicts

`bash scripts/ci-status.sh [commit or tag]` judges the newest CI run at once. `bash scripts/ci-wait.sh [commit or tag] [minutes]` waits for its end first, 45 minutes if not told otherwise and 60 at most. Both only read. They print one word, the state of each job, and the next step. The full logs of failed jobs are in `target/logs/ci/`.

| Verdict | Exit code | Meaning | What to do |
|---|---|---|---|
| `GREEN` | 0 | Every job passed, macOS included. For a tag, it is published | Go on |
| `NO-RUN` | 3 | There is no run, for example for a push of `.md` files only | Look at the commit before |
| `RUNNING` | 10 | Not finished | `bash scripts/ci-wait.sh` |
| `NO-MACHINE` | 20 | Nothing failed, but GitHub had no machine for some jobs | The owner runs the failed jobs again |
| `INFRA-REFUSED` | 21 | Nothing of ours failed, but another server refused a download. The line that proves it is shown | On `main`, the owner runs the failed jobs again. For a tag, the owner first judges that line |
| `REAL-FAILURE` | 30 | Anything else, also if it is not clear | **Never run it again.** On `main`: fix, test, push. For a tag: see below |
| `SUPERSEDED` | 40 | A newer push replaced the run | Look at the newer run |

**Running jobs again** is only for failures that are not ours, since anything else could hide a fault that comes and goes. It uses the same commit and the same tag. The owner does it on the page of the run with "Re-run failed jobs", or with `bash scripts/owner-rerun.sh` in their own terminal. That script refuses everything but `NO-MACHINE`, and `INFRA-REFUSED` on `main`.

`bash scripts/ci-flow-test.sh` tests all of this with samples of real runs.

## If the tag run fails

- **Something of ours failed** (`REAL-FAILURE`): fix it on `main`, and release it as the next patch, from step 1. The failed version never appears on the Releases page, and its number is not used again. Say so in the changelog.
- **GitHub gave a job no machine, or a server refused a download:** see above. Afterwards, `bash scripts/ci-wait.sh v0.1.5 60` and `bash scripts/release-check.sh` finish what `ship.sh release` began. That one refuses a tag that exists.
- **The publishing step failed:** first run `bash scripts/release-check.sh`. If it left a draft, the owner deletes the draft on GitHub. The tag stays. Then release the next patch.

## If a release is bad

The tag is never deleted or moved.

1. The owner opens the release on GitHub and marks it as a pre-release. GitHub's "latest" then points to the good release before it.
2. **Before 1.0.0, the install scripts take the newest version even if it is a pre-release.** To keep them from installing the bad one, the owner turns the release into a draft instead.
3. `bash scripts/release-check.sh` shows the new state.
4. The fix is released as the next patch.

This does not reach people who already installed it. Android also refuses to install an older version over a newer one, so there only the next patch helps.

## Android signing key

Android installs an update only if it has the same signing key as the installed app. CI signs a tag's build with the owner's key, and stops if the key is missing. All other builds have a debug key, which differs from build to build.

The key is not in this repository, and must never be. It is in two GitHub Actions secrets:

| Secret | Content |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | The keystore file, a PKCS12 file with one key called `sharelink`, as base64 |
| `ANDROID_KEYSTORE_PASSWORD` | Its password |

The SHA-256 fingerprint of its certificate is in `docs/android-signing-cert.txt`. It is public: every released APK contains the certificate. Nobody needs to compare it by hand:

- The tag run compares the APK with it after the build, and again right before publishing. With another key, a debug key or no valid signature, nothing is published.
- `scripts/release-check.sh` does the same with the published APK. It needs `apksigner` from the Android build tools in `ANDROID_HOME`, and fails without it.
- `scripts/release-test.sh` and `scripts/signature-test.sh` prove in every CI run that a wrong key is refused.

**Changing the key needs the owner's approval.** Only after that may `docs/android-signing-cert.txt` be changed, in a commit of its own that says so. The owner replaces the two secrets. If the check fails, never change the file to make it pass: find out which key signed the APK. With a new key, installed apps cannot be updated, as described below.

GitHub never shows a secret again, so the two secrets are not a backup. If the key is lost, no installed app can be updated: everyone must remove it, install a new one and pair again. If someone else gets it, they can sign apps that phones accept as updates.
