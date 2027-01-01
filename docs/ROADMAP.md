# Sharelink roadmap

Status: draft, 2026-12-31. Nothing here is approved for building. Each bundle starts only after the one before is released and tried on real devices, and after the owner's yes to the bundle and to every new dependency, host and permission in it.

| Bundle | Version | Goal |
|---|---|---|
| A | 0.2.0 | Settings, look, fixes, phone hotspot, updates inside the app. Has its own plan |
| B | 0.3.0 | Send anything, faster |
| C | 0.4.0 | Works everywhere |
| D | 1.0.0 | Stable, reviewed, for everyone |

How to read it:

- **Size:** small is one concern in one place. Medium touches several parts or systems. Large needs its own design in [SPEC.md](SPEC.md) first.
- **New:** hosts, permissions and dependencies. "Nothing" means none of the three.
- Versions and licenses were looked up on 2026-12-31 and are checked again before asking for approval, together with everything a package brings along.
- **[HW]** can only be proven on real devices, by the owner.
- `iroh-ble-transport` is AGPL and is never added.
- A new message is always a negotiated feature in `Hello`. Versions up to 0.1.5 end a transfer when they get a message they do not know.

## Bundle B, 0.3.0: send anything, faster

### B1. Share target, "Send to", drag and drop

- **What changes:** files reach Sharelink from where they are. Android has its share sheet already. Windows gets an entry in "Send to", Linux one in the file manager's menu, macOS "Open with". On computers, files can be dropped on the window or on a device. The user still picks the device.
- **Risks:** a second start must hand its files to the app that runs, since only one may hold the device key. That handover must accept only the same user. A real share extension on macOS probably needs an Apple account, so it is left out. The menus differ between Linux desktops.
- **New:** `desktop_drop` 0.9.2 (Apache-2.0), for drag and drop. **It cannot be added today:** it needs `cross_file` 0.4, and parts of our `file_selector` 1.1.0 allow only 0.3. If that is still so when B starts, the choice is our own code in the three desktop runners, without a dependency, or waiting.
- **Size:** medium. With our own drag and drop, large.
- **Proof:** tests for the handover with odd names, many files and another user. Install script tests for the menu entries. Widget tests for dropping. **[HW]** each menu on a real system.

### B2. Text, links and clipboard

- **What changes:** a short text or link can be sent like a file. The receiver sees it with "Copy", and for links "Open". The clipboard is read only when the user taps "Send clipboard".
- **Risks:** text can hold passwords, so it is never logged and is not kept in the history. Links come from another device: the full address is shown, only `http` and `https` can be opened, and never by itself. Older versions need a clear "not supported there".
- **New:** nothing. One new message, limited to 64 KiB.
- **Size:** medium.
- **Proof:** compatibility test with an older version. Fuzzing of the message. Tests for hidden characters, too long text and other kinds of links.

### B3. Queue with 2 or 3 transfers at once

- **What changes:** folders and several files in one transfer work today. New is a visible queue: 2 transfers run at once, 3 as a setting, the others wait. The user can reorder, pause and remove.
- **Risks:** more at once can be slower on weak Wi-Fi or slow disks, so the default follows measurements. The queue must survive a restart without sending something twice.
- **New:** nothing.
- **Size:** medium.
- **Proof:** property tests that nothing is lost, doubled or stuck in any order of actions. A crash test at random points. Speed with 1, 2 and 3 on a fast and a slow simulated link.

### B4. Accept automatically from trusted devices

- **What changes:** a switch for each device, off by default. With a size limit, for example 1 GB per transfer. Programs and scripts always ask, with a warning. Everything accepted this way is shown in a notification and in the history.
- **Risks:** the most sensitive item in B. A stolen or hostile paired device could fill the disk or place files unnoticed. So there is also a daily limit, the free space check stays, and pairing again turns the switch off. A list of dangerous file types is never complete, and the app must not claim that it is.
- **New:** nothing. On Android, it works only while the app runs, until C5.
- **Size:** medium.
- **Proof:** tests first, since it decides who gets in: limit reached exactly and by one byte, many small transfers, double endings such as `photo.jpg.exe`, hidden characters in names, a removed device, a damaged settings file, which must count as off.

### B5. Search in the history

- **What changes:** a search field for file and device names, and filters for sent, received and failed.
- **Risks:** low. The list has at most 5,000 entries.
- **New:** nothing.
- **Size:** small.
- **Proof:** tests with 5,000 entries, accents, upper and lower case, and large text on small screens.

### B6. Send only what changed

- **What changes:** if the receiver has an older copy of a file from the same device, only changed 1 MiB pieces are sent. The rest is copied from the old file. The old file stays, as today.
- **Risks:** our hashes depend on the place in the file. It therefore helps when data is added at the end or changed in place, as in disk images or logs. **It does not help when something is inserted at the front,** and rarely with documents, photos or archives. Both sides must read the whole file first, which can take longer than sending on fast Wi-Fi. The receiver would also tell which pieces it has, so it only looks at files it got from that same device.
- **New:** nothing. One new message and a negotiated feature.
- **Size:** large.
- **Recommendation:** last in B, and only if a measurement with the owner's own files shows a real gain.
- **Proof:** property tests that the result always equals the new file. Tests with an old file that changes meanwhile, is damaged or is a link. A comparison with sending everything.

### B7. Many small files faster

- **What changes:** small files already travel on streams of their own, 8 pieces at a time. New is a higher number for small files, chosen by measurement, or several small files in one stream.
- **Risks:** more streams do not add bandwidth, and they cost memory on phones. 10,000 files took 4 s on one computer, so the gain is mostly on links with a delay. If a measurement shows none, this is dropped.
- **New:** nothing. Only packing would need a negotiated feature.
- **Size:** small for the number, medium for packing.
- **Proof:** 10,000 and 100,000 files, with a delay of 0, 5 and 50 ms, with speed and memory for both sides. The crash tests must still pass.

### B8. Mark received files as downloaded

- **What changes:** Windows and macOS learn that a file came from another device, and warn before a program is started. Windows gets the "mark of the web", macOS the quarantine mark.
- **Risks:** users see more warnings, which is the purpose. Drives such as FAT cannot store the mark. Then the file is still saved, and Diagnostics says so. Linux and Android have no such mark.
- **New:** `rustix` 1.1.6 (Apache-2.0 WITH LLVM-exception, Apache-2.0 or MIT), to set the mark on macOS. It is in the build already through `fs4`. Windows needs nothing.
- **Size:** small.
- **Proof:** CI on Windows and macOS reads the mark back for single files, folders and resumed files. **[HW]** the warning appears when a received program is opened.

### B9. Slow down unknown devices

- **What changes:** attempts from devices that are not paired are limited, per address and in total. Paired devices are not slowed down.
- **Risks:** keys can be changed at will, so a limit per key is useless. Several devices can share one address, so a limit that is too strict would block pairing. The list of addresses has a fixed size.
- **New:** nothing.
- **Size:** small.
- **Proof:** a flood of 10,000 attempts while a paired device sends: the transfer continues, memory stays within a limit, and pairing works again right after.

### B10. Right-click "Send to phone"

- **What changes:** the menu entries of B1 in the file managers of Linux, Windows and macOS are called "Send to phone" if only one phone is paired, and "Send with Sharelink" otherwise. Built together with B1.
- **Risks:** as in B1. On Windows 11, entries without a signed package are only under "Show more options". On macOS it is a Quick Action, which the user may have to turn on once.
- **New:** no package, permission or host.
- **Size:** medium, with B1.
- **Proof:** install script tests for adding and removing the entries, with spaces and odd names. **[HW]** each file manager.

### B11. Folder sync from the phone

- **What changes:** a folder chosen on the phone is copied to one laptop whenever both are nearby. One way only: nothing is ever deleted or changed on the phone, and a file deleted there stays on the laptop.
- **Risks:** it accepts files without asking, so it needs B4 and its limits first. The phone finds the laptop only while the app runs, until C5. A file that is still being written must not be sent half.
- **New:** no package or host, and no permission: Android's folder picker gives lasting access to the chosen folder only.
- **Size:** large.
- **Proof:** property tests that nothing is lost or sent twice, also after a restart. Tests with a folder that is gone, and with a changed file. **[HW]** the camera folder of a real phone.

### B12. Send to several devices at once

- **What changes:** this works already, with "Send to several devices": each device gets a transfer of its own. New is only that the chosen group is offered again the next time.
- **Risks:** low. The same data goes over the Wi-Fi once for each device.
- **New:** nothing.
- **Size:** small.
- **Proof:** tests for a group with a removed device. `scripts/multi-device.sh` stays.

### B13. Shared clipboard

- **What changes:** a switch for each device, off by default and needed on both. Text that is copied on one device can then be pasted on the other. Builds on B2.
- **Risks:** **privacy:** passwords are copied too, so what a password manager marks as secret is skipped, and nothing is logged or kept. Android lets an app read the clipboard only while it is on the screen, so from the phone it works only then. Two devices must not send the same text back and forth.
- **New:** no package, permission or host.
- **Size:** medium.
- **Proof:** tests for the switch on one side only, loops, secret and too long text. **[HW]** each pair of systems.

### B14. "Send last photo" on the phone

- **What changes:** a shortcut on the app's icon and a tile in the quick settings send the newest photo or screenshot to a chosen device, after showing it.
- **Risks:** the wrong picture could be sent, so it is always shown first. With Android 14, the user can allow single photos only, and the newest may not be one of them.
- **New:** Android permissions `READ_MEDIA_IMAGES` (Android 13 and later) and `READ_EXTERNAL_STORAGE` (up to Android 12). No package or host.
- **Size:** medium.
- **Proof:** emulator tests with no photo, refused and partial access. **[HW]** the tile on a real phone.

### B15. Find my phone

- **What changes:** "Ring" in the menu of a phone makes it ring loudly until someone taps "Found".
- **Risks:** a paired device could annoy, so the phone has a switch for it, and it stops after a minute. It works only while the app runs, until C5, which the button says. In "Do not disturb" it may stay silent.
- **New:** Android permission `VIBRATE`, which Android gives without asking. Ringing through "Do not disturb" would need `ACCESS_NOTIFICATION_POLICY` and is left out. No package or host. One new message.
- **Size:** small.
- **Proof:** compatibility test, tests for the switch and the limit. **[HW]** screen off and silent mode.

### B16. Notifications of the phone on the laptop

- **What changes:** notifications of apps the user picks are shown on one chosen laptop. Off by default, for each device.
- **Risks:** **the largest privacy risk in B:** Android's access covers all notifications, with private messages and login codes, and anyone at the laptop can read them. So no app is chosen at first, nothing is kept or logged, and the explanation says all this. Android hides login codes from such apps since version 15. For apps that do not come from a store, Android makes the permission harder to give.
- **New:** Android's notification access (`BIND_NOTIFICATION_LISTENER_SERVICE`), which the user gives in Android's settings. No package or host. One new message.
- **Size:** large.
- **Recommendation:** last in B, and only with the review in D2.
- **Proof:** tests first: nothing is sent for an app that was not chosen, or to another device. **[HW]** real apps.

### B17. Send later

- **What changes:** a transfer can wait until the phone is on Wi-Fi and charging. Builds on the queue in B3.
- **Risks:** the other device must be there at that moment, so it can take days, which the list says. Files can change or go away meanwhile.
- **New:** Android permission `RECEIVE_BOOT_COMPLETED`, given without asking, only so that it survives a restart of the phone. No package or host.
- **Size:** medium.
- **Proof:** tests for conditions that come and go halfway. **[HW]** one night on a real phone.

**Order:** B8, B9, B5, B2, B13, B3, B12, B1 with B10, B14, B15, B7, B4, B11, B17, B6, B16. Protection comes before accepting automatically. B10 to B17 were added on 2027-01-01 by the owner and are not approved for building yet. Together they are more than one version can hold, so B is likely to become two.

## Bundle C, 0.4.0: works everywhere

### C1. Phone hotspot and Wi-Fi Direct

- **What changes:** without a shared network, a phone opens a hotspot from the app and shows its name and password, also as a QR code. Another Android phone joins after Android's own question. On computers, the user joins as with any Wi-Fi. Then everything works as on a normal network.
- **Risks:** Android's hotspot for apps has no internet, and the joining device may lose its own connection meanwhile. It fails on some phones, or while normal tethering is on. The earlier network must come back, also after a crash.
- **Wi-Fi Direct** works only between Android phones, where the hotspot does the same job. Recommendation: build it only if tests show phones where the hotspot fails.
- **New:** Android permissions `CHANGE_WIFI_STATE`, `NEARBY_WIFI_DEVICES` (Android 13 and later) and, up to Android 12, `ACCESS_FINE_LOCATION`. Joining from the app probably also needs `CHANGE_NETWORK_STATE`, to be confirmed. No dependency and no host. No Bluetooth.
- **Size:** large.
- **Proof:** tests for the QR code with special characters, and for every way it can fail. **[HW]** nearly everything else: 1 GiB in both directions, refused permissions, going back to the old Wi-Fi, and a table of the phones tried.

### C2. Receive once as a guest

- **What changes:** someone who is not paired gets files once, by link or QR code plus a passcode. The link ends after one use or 10 minutes, and no pairing is stored.
- **Risks:** a new way in for strangers, so it opens only while its screen is open, and ends after a few wrong passcodes. The passcode is told separately, since anyone who sees the link has the rest.
- **Open decision:** a guest **with** Sharelink is safe with what we have, since the link names the device and carries a secret. A guest with **only a browser** is not: a browser does not trust a certificate on a local network, and without one the transfer has no proper encryption. Recommendation: only with Sharelink, in 0.4.0.
- **New:** nothing. The messages for pairing or a new protocol name change, so this needs its own approval.
- **Size:** large.
- **Proof:** tests first: used, expired and guessed links, two guests at once, a device in the middle, and a guest who asks for other files. Then the outside review in D2.

### C3. Transfers over the internet

- **What changes:** paired devices also find each other away from home, if the user turns it on. Off by default. iroh first tries a direct connection. If that fails, encrypted data goes through a relay.
- **Risks:** the relay sees device IDs, IP addresses, times and amounts, but no contents or names. It costs money for each byte, needs updates and watching, and needs access control from the first day. A mobile plan can be used up, so the app asks before using one. On Android it works only while the app runs.
- **New:** one host, **the owner's own**, with a name that is not decided yet. Never n0's public relays or DNS. In the app `iroh-relay` 1.7.0 (MIT or Apache-2.0), which is in the build already through iroh. The same package as a server on that host, with its own certificate.
- **Size:** large. This is Phase 4 of the [plan](PLAN.md), which is **not approved.**
- **Proof:** a relay inside CI: direct paths blocked, relay stopped halfway, a device without permission, and a search for names and contents in what the relay sees. With the switch off, no packet leaves the local network. **[HW]** home Wi-Fi to mobile data.

### C4. Tray icon and start with the computer

- **What changes:** closing the window can leave Sharelink running in the tray, so files can arrive. A second switch starts it with the computer. Both are off by default.
- **Risks:** people may not notice that it still runs, so the first time it says so. GNOME shows tray icons only with an extension. Without a tray, closing must really close. Removing the app must remove the start entry.
- **New:** `tray_manager` 0.9.2 (MIT), for the icon. It brings `nativeapi`, `nativeapi_flutter` and `cnativeapi`, which are young, so their code is read before asking. For starting with the computer we need no package: `launch_at_startup` 0.6.0 (MIT) exists, but one small file or entry per system does it.
- **Size:** medium.
- **Proof:** tests for the start entry with spaces in the path, and for turning it off. CI starts the app hidden and sends it a file. **[HW]** log out and in on each system, sleep and wake, GNOME and KDE.

### C5. Ready in the background on Android

- **What changes:** with a switch, off by default, a lasting notification keeps Sharelink ready while the phone does something else.
- **Risks:** battery, and phone makers that stop such apps anyway. Without a push service, which would need Google and a server, it is never certain. The app must say so.
- **Measure first [HW]:** battery per hour, how long the phone stays reachable with the screen off, on at least two makes of phones. Build it only if it holds for a night at a cost the owner accepts.
- **New:** probably no new permission, since the kind of service is in use for transfers. Asking Android to leave the app out of battery saving would need `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`, and only if the measurement shows that it helps.
- **Size:** medium, plus several days of measuring.
- **Proof:** the emulator closes the app, then accepts and declines. **[HW]** one night on each phone.

**Order:** C5 measurement, C4, C1, C5, C2, C3. The internet part comes last, since it needs a decision, a server and the most review.

## Bundle D, 1.0.0

### D1. Stable protocol and version policy

- **What changes:** a written promise. All 1.x versions work with each other, additions are negotiated features, and files on disk stay readable. It also says how long 0.x devices still work. `sharelink/1` is then fixed.
- **Risks:** mistakes stay for years, so SPEC is compared with the code line by line first.
- **New:** nothing.
- **Size:** medium.
- **Proof:** stored examples of every message and file format, which each version must read. The compatibility matrix below.

### D2. Security review

- **What changes:** someone from outside checks pairing, key storage, guests, automatic accepting, parsers and the updater. Findings are fixed before 1.0.0.
- **Risks:** cost and waiting time. Large findings can move the date. An own review by Claude prepares it but does not replace it.
- **New:** no dependency. The owner chooses the reviewer and the budget.
- **Size:** large.
- **Proof:** no open serious finding, and a test for each fixed one.

### D3. Accessibility

- **What changes:** everything works with a screen reader, with the keyboard alone, with large text and with strong contrast.
- **Risks:** low. Automatic tests find only part of the problems.
- **New:** nothing. Flutter's own checks are used.
- **Size:** medium.
- **Proof:** Flutter's checks for tap size, labels and contrast on every screen. A keyboard-only test of pairing and sending. **[HW]** TalkBack, VoiceOver, Narrator and Orca.

### D4. More languages

- **What changes:** all texts move to language files. English stays the default. The owner chooses the first other languages.
- **Risks:** longer words break small screens. Error texts from the Rust core are English sentences today, and must become codes that the app translates. Security questions, such as comparing the pairing code, need a native speaker.
- **New:** `flutter_localizations`, part of Flutter (BSD-3-Clause), and `intl` 0.20.3 (BSD-3-Clause), for texts, dates and plurals.
- **Size:** large.
- **Proof:** a test that no text is missing, and screenshots in each language plus one made-up language with very long words.

### D5. User guide

- **What changes:** a short guide: install, pair, send, what to do if devices do not find each other, and what is private. The help inside the app says the same.
- **Risks:** it gets out of date. Each release checks it.
- **New:** nothing.
- **Size:** small.
- **Proof:** a first-time user pairs and sends in under 2 minutes with it. A link check in CI.

**Also to decide before 1.0.0:** an Apple Developer account and a Windows certificate. Without them, both systems warn about every download, and updates on computers have only the checksum as protection.

## Test strategy

Every new kind of test first has to fail on purpose once, so that we know it works. A flaky test is never repeated until it passes: the cause is found first.

| Test | What it does | When | New |
|---|---|---|---|
| Property tests | Random orders and sizes for queue, resume, changed files and limits. A failure is reduced to the smallest case and kept | Every push | `proptest` 1.12.0 (MIT or Apache-2.0), tests only |
| Fuzzing | Damaged input for messages, chunk headers, links, stored files, mDNS records and update lists. Our simple version runs already; the new one follows the code paths | 1 minute for each on every push, hours each night, 24 hours before 1.0.0 | `cargo-fuzz` 0.13.2 (MIT or Apache-2.0) and `libfuzzer-sys` 0.4.13 ((MIT or Apache-2.0) and NCSA), plus a nightly Rust toolchain. Tests only |
| Network chaos | Loss, delay, pauses, a changed address, a cut in the middle. Simulated in our code today, and with Linux `tc netem` in CI, which has the rights for it | Short on every push, long each night | Nothing |
| Compatibility matrix | The new version against the last release, 0.1.5, and later each 1.x, in both directions, with pause and continue. Extends `scripts/old-version-test.sh` | Every push for the last release, all before a release | Nothing |
| Upgrade and installer tests | Install the old version, pair, update by script and in the app, then check key, devices, settings and history. Also a broken update | Every push with stand-ins, real files before a release | Nothing |
| Soak | Hours of transfers with breaks. Memory, open files and leftover files must not grow | Each night | Nothing |
| Golden screenshots | Each screen, light and dark, small and large text, compared with a stored picture. On Linux only, since fonts differ between systems | Every push | Nothing, part of Flutter |
| Performance gates | Speed, memory, start time and app size against the last release, measured on the same machine in the same run, several times. A clear loss stops the build | Before a release, and each night | Nothing |
| Real-device checklist | One list per release, with system, version, result and date. Not run means "not run", never "passed" | Before each release, by the owner | Nothing |

**The lists for real devices:**

- **Every release:** install over the old version, paired devices still there, a file in each direction between each pair of systems, pause and continue, Wi-Fi off for a minute, screen off.
- **B:** each "Send to" menu, drag and drop, warnings for received programs, automatic accepting up to its limit.
- **C:** hotspot with each phone, a night in the background, tray after logging in again, home to mobile data.
- **D:** screen readers, each language by someone who speaks it, a new user with only the guide.

**Nightly tests** need a scheduled CI workflow of their own. It publishes nothing and is separate from the release jobs. GitHub's machines differ in speed, so a single slow run is a hint and not a proof.

## Decisions the owner has to make

1. **B1:** own code for drag and drop, or wait for the packages?
2. **B6:** measure first, and drop it if the gain is small?
3. **C2:** guests only with Sharelink, as recommended?
4. **C3:** approve internet transfers at all, and on which host, for whom, with what budget?
5. **C5:** how much battery per night is acceptable?
6. **D:** reviewer and budget, languages, Apple account and Windows certificate.
