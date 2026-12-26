# Releasing

## Rules

- A tag is `vMAJOR.MINOR.PATCH`, such as `v0.1.1`, with nothing after it. Each release raises the last number by 1. The older `-test` and `-rc` tags stay as they are.
- Only a pushed tag publishes. A push to `main` never does. A manual run of the workflow builds, tests and packs everything, but publishes nothing.
- Test builds are the artifacts of any CI run, not tags.
- **A pushed tag is never deleted or moved.** Whatever goes wrong, the fix is the next patch.

## Who does what

| Who | What |
|---|---|
| Claude, only after the owner says "release" | Steps 1 to 6 below, and the checks after them |
| The owner | Marks, edits, deletes or publishes releases on GitHub, runs failed jobs again, holds the signing key |

## Order

1. **Check.** Everything for the release is committed, and `CHANGELOG.md` lists it under "Unreleased".

   ```bash
   bash scripts/check.sh
   bash scripts/release-test.sh
   bash scripts/bump-version-test.sh
   ```

2. **Push `main`** with `bash scripts/push.sh`.
3. **Wait until CI is green** on every platform for that commit. Read it with `bash scripts/ci-latest.sh`.
4. **Version commit.** Set the version, read the diff, run `bash scripts/check.sh` again, and commit these four files alone:

   ```bash
   bash scripts/bump-version.sh 0.1.2
   git diff
   git add Cargo.toml Cargo.lock app/pubspec.yaml CHANGELOG.md
   git commit -m "Release 0.1.2"
   ```

5. **Push `main` again**, and wait until CI is green for the version commit too.
6. **Tag that commit** and push the tag:

   ```bash
   bash scripts/release.sh check v0.1.2
   git tag v0.1.2
   bash scripts/push-tag.sh v0.1.2
   ```

7. **The tag run** checks that the tag fits both version numbers, that `CHANGELOG.md` has a section for it, and that the commit is on `main`. It then builds and tests every platform, packs the files, writes `SHA256SUMS`, verifies it, checks that the APK is signed with the release key, and publishes a normal release. If anything fails, nothing is published.
8. **Check the release** with `bash scripts/release-check.sh`. It must say `Draft: false`, `Pre-release: false`, name the new version as GitHub's "latest", and show `PASS` for both the checksums and the signing key.
9. **Test the installers** on real computers with the commands from the README. They must name the new version. On Android, install the APK over the version before, and check that the paired devices are still there.

## If the tag run fails

- **Something of ours failed:** fix it on `main`, and release it as the next patch, from step 1. The failed version never appears on the Releases page, and its number is not used again. Say so in the changelog.
- **GitHub gave a job no machine** (cancelled, with no steps and no log): the owner may choose "Re-run failed jobs" on that run. It uses the same tag and the same commit.
- **The publishing step failed:** first run `bash scripts/release-check.sh`. If it left a draft, the owner deletes the draft on GitHub. The tag stays. Then release the next patch.

## If a release is bad

1. The owner opens it on GitHub and marks it as a pre-release, or turns it into a draft. GitHub's "latest" then points to the good release before it, and so do the install scripts.
2. `bash scripts/release-check.sh` shows the new state.
3. The fix is released as the next patch.

This does not reach people who already installed it. Android also refuses to install an older version over a newer one, so there only the next patch helps.

Until v0.1.1 is published, the install scripts still take the newest version, pre-release or not. They change right after it.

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
