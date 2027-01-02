# Sharelink plan

Status: draft 1, 2026-12-20. Design details are in [SPEC.md](SPEC.md).

## Approved scope (2026-12-20)

The owner approved same-Wi-Fi transfer, pairing and resume (Phases 0 to 3), then the app (Phase 5) and the phone hotspot (Phase 6, step 2). Phase 4, the internet relay, is on hold. Until it is approved, devices connect only on a local network, and tests that need a relay do not apply.

## Scope addition (2026-12-24)

The owner approved these, in this order. A batch starts once CI is green for the one before.

1. The finished transfer that stays "active" on Android, and transfer speed.
2. Transfer screen and look: progress, main screen, online status, history, showing files in their folder. Also a "connected via" label on device cards and active transfers, with a sheet that explains it. It follows a change of path without restarting the transfer. Addresses in it are local only and are never logged at the default level.
3. Devices and settings: renaming, removing for real, more settings, the option for local network connections, update check, and an icon for the other device's system (optional platform field in `Hello`). The update check compares version numbers with GitHub's "latest" release, which is never a draft or a pre-release (changed 2026-12-25).
4. Android file picker, and an app icon of our own.

- [ ] device **[HW]**: on Windows, macOS and Android, "Check for updates" in Settings gets an answer. Once there is a newer release, "Download" opens its page in the browser. (Asking GitHub was tried by hand on Linux on 2026-12-25, with `cargo test -p sharelink-core --lib -- --ignored github`.)

New dependencies, new network hosts, and changes to the messages or to pairing still need a yes each. iOS is not approved.

## Version 0.2.0 (approved 2026-12-31)

Built in this order, and pushed once. What comes after it is in [ROADMAP.md](ROADMAP.md).

1. **CI:** the temporary step that repeated the transfer tests on macOS goes. The failure it looked for (run 52218665497) did not come back.
2. **Version numbers:** `scripts/bump-version.sh` also accepts the next minor version.
3. **Settings, About, Updates, device cards**
   - One settings page on every system, with the cards Device, Receiving, Network, Appearance, Updates and About. Changes apply at once. The name is saved when its field is left, and when the app is hidden.
   - About has the version, the build and "Copy version info".
   - Updates says "You have the latest version", "Version X is available" or "Could not check". It still asks GitHub at most once a day by itself.
   - A device card has one line, such as "Linux · Nearby". The ID is in the menu, and the address and connection type are in the details.
4. **Installing updates from inside the app**, only after a tap on "Update"
   - Checks the free space, gets `SHA256SUMS` of exactly that version and the one file for this system, and continues after a break. A file with a wrong checksum is deleted and never installed. The file must also be Sharelink, for this system, in the promised version.
   - Android: an explanation, Android's permission page if needed, then Android's own question.
   - Computers: the new version is unpacked beside the old one. A helper from the new version waits until Sharelink has closed, swaps the two folders and starts the new one. If that does not report a good start, it puts the old one back.
   - If the folder is not writable, or for a test build, there is only "Download". A system where this is not solid keeps "Download" too.
   - New: the hosts `github.com` and `release-assets.githubusercontent.com`, the Android permission `REQUEST_INSTALL_PACKAGES`, and `sha2` as a direct dependency. See [DEPENDENCIES.md](DEPENDENCIES.md).
5. **Phone hotspot, fallback only:** with "Connect by address" on for both, a computer also tries the network's gateway, which is the phone on a hotspot. The existing key check decides. If reading the gateway needs a new package, this is left out.

Not in 0.2.0, still open:

- Changes to the look, which wait for the owner's notes on 0.1.6.
- Fixes from the owner's phone test of 0.1.6, which has not been done yet.
- Why devices do not see each other on a phone hotspot. This needs Diagnostics from both devices, taken on the hotspot.
- "Stay ready in the background" on Android (owner: not in 0.2.0).
- A pause by the receiver was said only in the packet that closes the connection. If that packet was lost, the sender showed "Waiting" and tried again by itself. Solved in 0.2.1.

To test on real devices. The owner released 0.2.0 on 2026-12-31 without running these or the device tests of the phases below, and accepts that. All of them are open:

- [ ] device **[HW]**: pairing by QR, transfers in both directions with a folder and the share sheet, a pause on the phone, notifications, green dots, a transfer with the screen off, and Wi-Fi off for 60 seconds.
- [ ] device **[HW]**: the new settings page on a phone. Each change counts at once, and a name being typed is kept when the app is hidden.
- [ ] device **[HW]**: a computer on a phone's hotspot, with "Connect by address" on for both, sends a file to that phone without a typed address.
- [ ] device **[HW]**: once there is a release after 0.2.0, "Update" installs it on the phone and on each computer. Wi-Fi is turned off halfway and on again, and the download continues. Paired devices and settings are still there afterwards.
- [ ] device **[HW]**: refusing the Android permission to install says what to do, and changes nothing.

## Version 0.2.1 (approved 2027-01-01)

1. **Look:** dark glass with a soft glow, and a light mode to match. One accent, an ice blue. All colors, sizes, weights and animation times are in `app/lib/theme.dart`, and a test refuses them anywhere else. Layout, texts and behaviour are unchanged, except that the first start is dark. No new package or font.
2. **Pause by the receiver** is a message that the sender confirms (SPEC 7.3). Versions up to 0.2.0 work as before.
3. **Findings from the device tests:** none yet. Each gets its cause, a fix and a test here. For devices that do not see each other on a phone hotspot, Diagnostics from both is needed, taken on the hotspot.
4. **Roadmap:** B10 to B17, only as a plan.

- [x] auto: contrast in both modes, also over the brightest part of the glow (`app/test/look_test.dart`).
- [x] auto: a pause arrives although the receiver's packets are lost for 0.4 seconds, and an older sender gets no message it does not know (`crates/sharelink-net/src/pause_test.rs`).
- [ ] device **[HW]**: the new look on a phone and on a computer, light and dark, outdoors too. Scrolling a long list of transfers stays smooth on an older phone.
- [ ] device **[HW]**: "Reduce animations" in Settings, and the phone's own setting, stop the movement between screens.
- [ ] device **[HW]**: a phone that receives pauses ten times on weak Wi-Fi. The laptop says "Paused" each time, never "Waiting".

The device tests of 0.2.0 above stay open too.

## Version 0.2.2 (approved 2027-01-01)

1. **Look:** flat "Ink" instead of glass, in dark and light (SPEC 9.7). Layout and behaviour change only as in 4 and 5. No new package or font. This replaces the look of 0.2.1, so its device test is done with this one.
2. **Icon, logo and accent:** new artwork on every system and in the app, without a tile, and its green as the accent (SPEC 9.7).
3. **Buttons:** no action is plain text any more, and all have the same corners.
4. **Transfers as cards or as a table**, chosen in Settings (SPEC 9.8).
5. **Two tabs** on the main screen of a phone, Devices and Transfers. Settings is one short page (SPEC 9.8).
6. **Compact layout:** one row per device, at most three lines per transfer, and one line for an empty list (SPEC 9.8).
7. **Updates with one tap**, in one slim line from the offer to the restart (SPEC 9.6).

8. **Getting Sharelink:** a page in the app, the top of the README and of each release page, with the same QR code and commands (SPEC 9.9).

- [x] auto: the QR code means exactly the address of the newest APK (`crates/sharelink-core/tests/codes.rs`), and the app, the README and the release pages have the same addresses, commands and pictures (`app/test/get_test.dart`, `scripts/release-test.sh`).
- [ ] device **[HW]**: the camera of a phone opens the download from the QR code on a screen and in the README.
- [x] auto: contrast in both modes, no gradient, glow, blur or shadow except below dialogs, the accent only on the main button, and the same corners and height for buttons on phones and computers (`app/test/look_test.dart`).
- [x] auto: icons and logos are the artwork, not moved, tinted or padded, and the logo fits the mode (`app/test/icon_test.dart`).
- [x] auto: Android shows none of its own icons and no light launch screen (`app/test/icon_test.dart`).
- [ ] device **[HW]**: the new icon in the launcher of a phone, round and themed, in notifications, on the launch screen, and on computers.
- [x] auto: the choice is saved, read back and used at once, and older and unknown settings mean cards (`crates/sharelink-core/tests/core.rs`, `app/test/bridge_test.dart`, `app/test/transfer_view_test.dart`).
- [x] auto: tabs and table fit phones and computers with text up to three times as large, the table has the buttons of the cards, and tabs change at once without animations (`app/test/transfer_view_test.dart`, `app/test/settings_page_test.dart`).
- [x] auto: at least 11 devices or 7 transfers fit on a phone screen of 390x844, the status of a device never wraps, a transfer has at most three lines, and every button on a phone is at least 48 high to the finger (`app/test/compact_test.dart`).
- [x] auto: one tap starts an update, the line shows each step, and an update goes on after the permission was given, also if the app was closed meanwhile (`app/test/update_test.dart`).
- [x] auto: the same in an Android emulator, with Android's real page and question (`scripts/android-smoke.sh update`, first passed at `f667c65`).
- [ ] device **[HW]**: an update from 0.2.2 to the next version on a real phone, with the permission still missing.
- [ ] device **[HW]**: the new look, the tabs and the table on a phone and on a computer, light and dark, outdoors too.

## Progress (2026-12-24)

CI passed on every platform for the first time at commit `a1f33dc`: tests on Linux, Windows and macOS, app builds that start on all three, and the Android app in an emulator. The discovery test runs only on Linux, where it passed 24 of 24 times. The owner has used the app on real Windows, Android and Linux devices. The acceptance tests marked **device** have not been run one by one, and macOS has only been tested in CI.

| Phase | Done | Still open |
|---|---|---|
| 0 | Workspace, CI file, toolchains, license and advisory check (`deny.toml`, `scripts/license-test.sh`), release process ([RELEASING.md](RELEASING.md)), with test releases so far | First normal release, v0.1.1, with the Android signing key. The install scripts change to GitHub's "latest" right after it |
| 1 | Command-line transfer, damaged chunks, hostile paths, parser tests with random and damaged input | Tests on two real machines: mDNS, speed against `iperf3`, packet capture |
| 2 | Links, 6-digit comparison, device list, unpairing, refusing unpaired devices, private discovery records, temporary name while pairing, device key encrypted on Windows and Android and checked for its permissions on Linux and macOS, starting over with a new key ([ADR 0001](adr/0001-device-key-storage.md)) | Capture of those records on a real network, key encryption on real phones (it passed on Windows and in the Android emulator), QR image (comes with the app), security review |
| 3 | Resume, crash recovery, automatic reconnecting, folders without receiving finished files again, free space check, clear error when the disk is full (`scripts/disk-full.sh`), removal of transfers unchanged for 7 days with a notice, pause from either side (close code 5), continuing from either side, both sides showing what is stored. Small files are flushed to disk in the background, up to 32 at a time: 100,000 took 75 s, before 296 s, with 39 MB of memory for the sender and 56 MB for the receiver (`scripts/many-files.sh`), and 10,000 took 4 s, before 23 s (`scripts/profile-many.sh`) | Full disk test on Windows and macOS (it passed in CI on Linux only), continuing from the receiver on real devices |
| 5 | Engine for the app (`sharelink-core`), bridge (`sharelink-bridge`), screens for devices, pairing, sending, questions, progress, history and settings, which devices are nearby, speed and time left, sending to several devices at once (3 devices, 1 GiB each: 3.0 s on one machine, at most 77 MB of memory per process, `scripts/multi-device.sh`), continuing what was being sent when the app closed, Android service that keeps a transfer running with the screen off (compiled in CI, never run during a transfer), Android share sheet (compiled in CI; the emulator check covers only refusing a private file), sending folders from Android (compiled in CI, never run) | Trials on real devices, including `[HW]` background transfers, the share sheet, sending folders and scanning QR codes on Android. Drag and drop is deferred, see Phase 5 |
| 6 | Not started | Everything |

## How phases work

- A phase is finished when its acceptance tests pass and the owner agrees. The next phase does not start before that.
- Each phase begins by listing the dependencies and network hosts it needs, with reasons, for approval.
- Tests are marked **auto** (runs in CI), **sandbox** (runs in this environment) or **device** (the owner runs it on real hardware).
- CI runs only after the owner pushes. Until then, Windows, macOS and Android results are unknown and are reported that way.

## Phase 0: specification, repository and CI skeleton

**Goal:** an agreed design and an empty project that builds everywhere.

Work:

- Agree on SPEC.md, and answer open questions 1 (license) and 2 (relay users).
- Make a Rust toolchain available. None is visible in the sandbox, and iroh 1.7.0 needs Rust 1.91 or later.
- Create the Cargo workspace:
  - `sharelink-proto`: messages, formats, versions. No input or output.
  - `sharelink-transfer`: chunks, hashing, journal, resume.
  - `sharelink-net`: the only crate that uses iroh.
  - `sharelink-core`: pairing, device list, public interface.
  - `sharelink-cli`: command-line tool.
- GitHub Actions on Linux, Windows and macOS: format, lint, test. Also an Android arm64 build of the core.
- A dependency license and advisory check, a committed `Cargo.lock`, and workflow actions pinned to commit hashes.
- Extend `.gitignore` to cover key and certificate files.

Acceptance:

- [ ] SPEC.md and PLAN.md approved by the owner.
- [ ] auto: the empty workspace builds and passes checks on Linux, Windows and macOS.
- [ ] auto: the core builds for Android arm64.
- [ ] auto: a test change that adds a forbidden license fails CI.

## Phase 1: command-line transfer, Linux to Linux, same Wi-Fi

**Goal:** prove the transport and chunk protocol, and measure speed early.

Work:

- `sharelink id`, `sharelink receive <folder>` and `sharelink send <file> --to <device-id>`.
- iroh without n0 presets, relays or lookups, and with mDNS discovery.
- `Hello`, manifest, chunk streams, hash check on arrival, safe file names, rename on completion.
- The connection is encrypted and authenticated from this first version. The device ID is typed by hand, as pairing comes next.

Acceptance:

- [ ] sandbox: two processes in one command transfer 0-byte, 1-byte, 1 MiB, 1 MiB + 1 byte and 1 GiB files with matching BLAKE3 hashes.
- [ ] sandbox: a deliberately damaged chunk is rejected and fetched again.
- [ ] auto: hostile paths (`../x`, absolute, links, reserved names) never write outside the receive folder.
- [ ] auto: fuzz tests of the message and header parsers run without a crash.
- [ ] device: two Linux machines find each other by mDNS and transfer a 1 GiB file.
- [ ] device: median of 5 runs reaches at least 80% of `iperf3` TCP on the same link, with nothing else running.
- [ ] device: a packet capture shows no traffic to any host other than the two machines.

**Decision point:** if the speed target is missed, profile first. If QUIC itself is the limit, consider a TCP and TLS data path for local networks before going further.

## Phase 2: pairing and encryption policy

**Goal:** pair once, then connect automatically. Refuse everyone else.

Work:

- QR and link pairing, and 6-digit pairing for nearby devices.
- Key storage, device list, unpairing, and rejection of unknown devices.
- Discovery records with rotating tags in place of the device ID.

Acceptance:

- [ ] auto: both pairing methods succeed, and then reconnect with no further input.
- [ ] auto: a device that was never paired, or has been unpaired, is refused before any transfer message is read.
- [ ] auto: a test attacker between the two devices cannot complete either pairing method.
- [ ] auto: if either user declines, neither device stores the other.
- [ ] auto: a used or expired QR secret is refused.
- [ ] device **[HW]**: on a phone, "Pair a device" and then "Scan QR" asks for the camera, and nothing before that does. The picture is upright, also with the phone on its side, and a code on a computer's screen is read within a few seconds. After refusing the camera, the app says why it cannot scan, and pairing by link still works.
- [ ] device: captured mDNS records contain no fixed identifier across two time windows.
- [ ] device **[HW]**: while the phone shows another app, just after Sharelink, files offered by a laptop appear in its notifications. "Accept" there starts the transfer, its progress is shown, and "Pause" and "Cancel" work. On a locked phone, "Accept" asks to unlock it. (Tried in the Android emulator by `scripts/android-smoke.sh`, except the locked phone and "Cancel".)
- [ ] device **[HW]**: a phone and a Linux laptop on one Wi-Fi both show a green dot. The phone shows another app for 5 minutes, and the laptop loses it. Within seconds of returning to Sharelink on the phone, both show it again. If one does not, "Diagnostics" on both says which side does not hear the other. (Simulated in `both_sides_hear_each_other_after_a_phone_returns`, but without a real Wi-Fi or Android.)
- [ ] device **[HW]**: with a green dot on both, the phone's Wi-Fi is turned off. After the refresh button on the laptop, the dot is gone within about 10 seconds. With Wi-Fi on again, pulling the list down on the phone brings both dots back within seconds. A device that is still there never loses its dot.
- [ ] device **[HW]**: two paired devices on a network that blocks mDNS, or with UDP port 5353 blocked by a firewall, do not see each other. With "Connect by address" on for both and restarted, the address from one device's Settings, typed into the details on the other, gets "answers there", and a file arrives. On Android, the port also works after the theme was changed while Sharelink was open.
- [ ] The pairing code gets a separate security review before Phase 3.

## Phase 3: resume

**Goal:** no interruption costs more than the chunks in flight.

Work: journal, `Want` ranges, recovery after a crash, changed source files, folders, pause and cancel, cleanup of old transfers.

Acceptance:

- [ ] auto: kill the receiver at 100 random points. Every transfer completes with the right hash.
- [ ] auto: the same for the sender.
- [ ] auto: after a clean stop, the data sent again is at most the chunks in flight.
- [ ] auto: a cut-off journal, a damaged journal and a damaged part file all recover.
- [ ] auto: a source file changed during the pause never produces a mixed result.
- [ ] auto: a full disk gives a clear error, and the transfer resumes once space is free.
- [ ] sandbox: a folder of 100,000 small files completes, with memory use recorded.
- [ ] device: turn Wi-Fi off for 60 seconds during a transfer. It continues without user action.
- [ ] device **[HW]**: a laptop sends a large file to a phone, and the phone pauses it. Both show the same number. The laptop's app is closed, "Continue" is tapped on the phone, and it says that it waits. Once the laptop's app is open again, the transfer continues from that number. (Tested between two devices on one computer, in `the_receiver_can_continue_before_the_sender_is_back`.)

## Phase 4: internet and relay

**Goal:** connect paired devices anywhere, and switch paths during a transfer.

Work:

- Run `iroh-relay` on a host the owner provides, with access control on.
- Relay list, home relay choice, direct connection attempts, path events shown in the CLI.
- Check the assumptions marked Phase 4 in the spec: path preference, migration, and relays behind one hostname.
- A short operator guide for the relay.

Acceptance:

- [ ] auto: transfer through a local relay with direct paths disabled.
- [ ] device: transfer between a home network and a phone hotspot, with the chosen path reported.
- [ ] device: start over the relay, then join the same Wi-Fi. The transfer moves to the local path without restarting.
- [ ] device: with UDP blocked, the transfer completes through the relay.
- [ ] device: stop the relay in use. Devices move to the second relay and the transfer resumes.
- [ ] auto: a device without permission is refused by the relay.
- [ ] auto: relay logs and a capture at the relay contain no file names or contents.
- [ ] device: connection time meets target N2 over 20 attempts.

## Phase 5: Flutter UI

**Goal:** an app people can use on all four platforms.

Work:

- **First, an Android trial:** the core running on a phone, with permissions, a background transfer and the 16 KB page check. This carries the most risk in the phase.
- Bridge interface: commands in, a stream of events out. No protocol logic in Dart.
- Screens: devices, pairing, send, incoming request, progress, history, settings.
- Share sheet on Android.
- **Deferred (owner, 2026-12-24): drag and drop on desktop.** The package `desktop_drop` (Apache-2.0) fits, but its current version 0.9.2 needs `cross_file` 0.4, and our `file_selector` 1.1.0 allows only 0.3. Look again when `file_selector` supports 0.4. Adding the package needs approval then.

Acceptance:

- [ ] auto: app builds for Linux, Windows, macOS and Android.
- [ ] auto: native Android libraries pass the 16 KB alignment check.
- [ ] device: all pairs among the four platforms can pair, and transfer in both directions.
- [ ] device: an Android transfer lasting 30 minutes completes with the screen off.
- [ ] device: refusing each permission gives a clear explanation and no crash.
- [ ] device: a first-time user pairs and sends a file in under 2 minutes without help.

## Phase 6: Bluetooth and Wi-Fi Direct

**Goal:** connect nearby devices that share no network.

Work, in this order, stopping when the remaining value is too low:

1. BLE discovery of paired devices.
2. Android hotspot for Android to desktop, with details exchanged over encrypted BLE.
3. Wi-Fi Direct for Android to Android.
4. BLE data for small items, only if open question 7 says yes.

Approved on 2026-12-24, to come with step 2: a "join this Wi-Fi" QR code. One device shows the network's name and password as a standard Wi-Fi code, and the other device's own camera app reads it and joins. The user types the password once, since apps cannot read saved ones. It is never logged. The app does not scan for Wi-Fi networks, so it needs no location permission for this.

Acceptance:

- [ ] auto: the code is right for names and passwords with special characters.
- [ ] device: a phone's camera app joins the network from the code.
- [ ] device: paired devices with Wi-Fi unconnected see each other within 10 seconds.
- [ ] device: Android to laptop with no shared network transfers 1 GiB through the hotspot.
- [ ] device: the same between two Android phones through Wi-Fi Direct.
- [ ] device: each device returns to its earlier Wi-Fi network afterwards, including after a crash.
- [ ] device: captured BLE advertisements contain no fixed identifier.
- [ ] A written table of which device pairs support which method, from real tests.

## Phase 7: hardening and packaging

**Goal:** safe to give to other people.

Work:

- External security review of pairing, key storage and parsers. Fix the findings.
- Longer fuzzing, and tests with loss, delay and changing networks.
- Packages: Linux (AppImage or Flatpak, and deb), Windows installer, macOS disk image, Android bundle. Until then, `install.sh` and `install.ps1` install from a release. `scripts/install-test.sh` tests the first with stand-ins. Neither has run on a real Mac or Windows computer.
- Signing through GitHub Actions secrets held by the owner, and checksums for releases.
- Decide on an Apple Developer account (open since 2026-12-24). With one, move the device key on macOS from the file to the data protection keychain. See [ADR 0001](adr/0001-device-key-storage.md).
- Relay limits and monitoring, a privacy statement, and an upgrade test between versions.

Acceptance:

- [ ] No open high-severity findings.
- [ ] auto: 24 hours of fuzzing without a crash.
- [ ] auto: the previous and current versions transfer in both directions.
- [ ] device: install, upgrade and remove work on a clean system on each platform.
- [ ] device: signed builds open without security warnings on Windows and macOS.
- [ ] Performance targets N1 to N5 measured and published.

## Build limits

- This sandbox is Linux. Windows and macOS builds and tests go through GitHub Actions.
- The repository is public since 2026-12-24, so GitHub's hosted runners are free, and every push tests all platforms.
- Sandbox commands cannot reach each other over the network, so network tests start both sides in one command. They do not replace tests on real devices.
- Hosted runners cannot test Bluetooth, Wi-Fi Direct or permission prompts.
- The sandbox allows only `github.com`, the crates.io hosts, `pub.dev` and `storage.googleapis.com`. Installing Rust normally needs `static.rust-lang.org`, and Android builds need Google's and Maven's repositories. The owner decides whether to allow them.

## Main risks

| Risk | Response |
|---|---|
| Android limits background work and network access | Trial at the start of Phase 5, or earlier if the owner prefers |
| iroh changes quickly and has one vendor | Keep it in one crate, pin versions, upgrade monthly |
| Users may confirm a pairing code without comparing it | Clear question in the app, no preselected answer. Links do not have this problem |
| Bluetooth needs separate code per platform | Last feature phase, in steps that can be dropped |
| Speed on fast networks and phones is unknown | Measured in Phase 1, with a decision point |
| Public relay costs and abuse | Access control from the first day. Limits before release |
