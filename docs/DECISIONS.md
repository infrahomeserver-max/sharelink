# Decisions

Small decisions made without asking, one line each.

- 2026-12-21: CI builds the Android app with the Java 21 that GitHub's machine already has, because Android's lint crashes on Java 17. Lint stays on.
- 2026-12-21: A tag such as `v0.1.0-test1` publishes a pre-release with the `gh` that GitHub's machine already has, so no new action is needed. Other tags are refused until builds are signed.
- 2026-12-22: Old unfinished transfers: the "notice" in SPEC 7.6 is given when they are deleted (a line in the CLI, a banner in the app), not days before, which would need saved state for a small gain. SPEC wording made exact.
- 2026-12-22: Age of a partly received file is the newest modified time of its part file and journal, so an append to either keeps both.
- 2026-12-22 (approved by the owner): Pause is close code 5, not a `Pause` message. Only the sender continues, by sending again.
- 2026-12-22: In the app, a receiver can pause only while data arrives. While it waits for a lost connection there is nothing to close, so the sender would not learn of it.
- 2026-12-22: `scripts/app-check.sh` also runs `dart format` on the same files as CI. `scripts/no-analytics.sh` turns off Flutter and Dart usage reports once per toolchain (approved by the owner).
- 2026-12-22: `scripts/fmt.sh` and `scripts/app-check.sh` wrap the formatting and app steps, so each is one command.
- 2026-12-23: Small files are flushed in the background instead of not at all, so a crash still cannot leave a damaged file in place. `FileDone` keeps its format but comes before the flush, except for the last file. The limit of 32 at a time stays well under the 256 open files macOS allows.
- 2026-12-23: The history is a text file with the last 200 ended transfers (SPEC 7.8), written by the core so that Dart keeps no data. Only the app writes it. If writing fails, the transfer still counts as done.
- 2026-12-23: `scripts/check.sh` and `scripts/app-check.sh` run steps that do not depend on each other at the same time. The same tests run.
- 2026-12-23: Android transfers in the background use a `connectedDevice` service, not `dataSync`, which Android limits to 6 hours a day. The app decides when it runs, from the transfers it already shows. No new package.
- 2026-12-24: Sending to several devices makes one transfer for each, not a group transfer, which is out of scope. No message changes.
- 2026-12-24: What was being sent when the app closed is listed as paused, not started by itself, so that nothing is sent without the user knowing.
- 2026-12-24: If the other device cannot be reached for 5 minutes, the app pauses the transfer instead of failing it.
- 2026-12-24: "Show in folder" opens only the receive folder, with `xdg-open`, and never a received file.
- 2026-12-24: The Android share sheet uses our own code, no package. The main screen is now `singleTask`, so that sharing never starts a second core on the same data.
- 2026-12-24 (approved by the owner): How the device key is stored, in [ADR 0001](adr/0001-device-key-storage.md). Decided without asking: the crate `sharelink-seal` holds the only hand-written unsafe code, so the other crates keep forbidding it; if a key cannot be encrypted, the app does not start instead of leaving it plain; the permission checks apply to macOS too.
- 2026-12-24: `scripts/windows-check.sh` compiles the Windows code on Linux. It does not run it.
- 2026-12-24: `scripts/screenshots.sh` draws the screens with invented data, since this sandbox has no display.
- 2026-12-24: Android sends a folder by copying it first, like files, with Android's own folder picker and no package. If one file cannot be read, the whole folder fails, so that nothing is left out unnoticed.
- 2026-12-24: Test builds optimize the libraries, not our own code. On 3 processors, the engine tests took 23 to 26 s before, with the processors about 90% busy, and 6 to 7 s after. That was why 400 MB transfers ran out of time on macOS in CI. Release builds are unchanged.
- 2026-12-24: Link-local IPv6 addresses in discovery records are ignored (SPEC 6.1). In CI, 100 of 100 connections over them failed, and 31 of 100 when IPv4 was given too, against none with IPv4 alone. Look again when iroh keeps the interface.
- 2026-12-24: The install scripts take the newest release from GitHub's API, since GitHub's "latest" link skips pre-releases. They install for one user only and refuse root. On Windows there is no script for the command-line tool, which is a single file.
- 2026-12-24 (approved by the owner): If the app takes over 20 s to start, it says so and offers "Try again". The core is created only once, whatever the number of attempts, because it has no lock on its data. So if the core itself hangs, only closing the app helps, and the message says that too. Each step of the start goes to the log, without paths or keys.
- 2026-12-24 (approved by the owner): The emulator check starts the app on three new virtual phones, since only a first start failed in CI. One failure fails the job, without another try.
- 2026-12-24 (owner): Scope addition approved: UI polish, a list of features in four batches, and an optional setting for connections over the local network. See PLAN.md.
- 2026-12-24 (owner): iOS is deferred. It needs an Apple Developer account, since an app signed for free stops working after 7 days.
- 2026-12-24 (owner): Tested on real devices so far: Windows, Android and Linux. macOS has only been tested in CI.
- 2026-12-24: A transfer that has arrived but is still being copied to Downloads on Android is shown as "Saving", without buttons to pause or cancel. If copying a file from an earlier transfer fails, the new transfer is not shown as failed, and the old file is tried again next time.
- 2026-12-24: The sender has its own rule for lost packets (SPEC 7.2), in about 100 lines of our code. The alternative was BBR3, which iroh's library has, but marks as experimental, and which would need `noq-proto` as a direct dependency.
- 2026-12-24: `receive` keeps the connection open in the background until the sender closes it. Before, a caller that dropped it at once could make the sender start again, which one test did now and then.
- 2026-12-24: `scripts/check-all.sh` runs the Rust and the app checks at the same time, after the code generator, which changes files.
- 2026-12-24: `scripts/history-scan.sh` looks for secrets in the git history with git and grep, so it needs no new tool. It finds known kinds only.
