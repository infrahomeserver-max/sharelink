# Changelog

What changed for users, newest version first. New entries go under "Unreleased", and `scripts/bump-version.sh` gives them their version.

## Unreleased

## 0.2.2 (2027-01-02)

- On Android, the icons in the status bar and the navigation bar fit the theme of the app, also if the phone uses the other one. They could be dark on dark or white on light.
- Much more fits on one screen: each device is one short row, each transfer has at most three lines, and headers, gaps and buttons are smaller.
- An update needs one tap on "Update". The same slim line then shows the progress, "Restart" on computers, or why it did not work, with "Try again". On Android, the tap leads straight to the system's page for the permission if it is missing, and the update goes on by itself afterwards.
- "Pair a device" has a new page, "Get Sharelink on another device": a QR code for the newest Android app, its link, and the commands for computers, each with a button to copy it.
- A calmer, flat look in dark and in light, instead of glass and glow.
- Settings is one short page. On a phone, the main screen has the tabs Devices and Transfers.
- Transfers can be shown as a compact table instead of cards: Settings, "Show transfers as".
- Actions that were plain text, such as "Check for updates", "Clear finished" and "Cancel", now look like buttons. So do pause, cancel and "Show in folder".
- A new icon on every system, also as a round and a themed icon on Android. Its artwork is the logo in the app too.
- On Android, the launch screen is dark with the new artwork instead of white, and notifications have the app's own icon.
- The accent color is the green of the new icon instead of ice blue.
- "Nearby" and "Connected" are in the color of other text, so that they do not look like buttons. The green dot stays.
- Not tried on real devices yet: everything new in this version.

## 0.2.1 (2027-01-01)

- A new look: glass cards with a soft glow behind them and an ice-blue accent, in dark and in light. Everything is where it was. "Reduce animations" turns off its movements too. Not tried on real devices yet.
- Sharelink starts in dark, also on a light system. Settings still has System, Light and Dark. If an earlier version has saved your settings, which it always did on Android, your theme stays as it was.
- When the receiving device pauses, the sending one now says "Paused" on weak Wi-Fi too. In rare cases it said "Waiting" and started again by itself. Both devices need this version for that. Not tried on real devices yet.

## 0.2.0 (2026-12-31)

- Settings is the same page on every system, in clearer groups. On Android too, each change now counts at once, without "Save".
- Each paired device has one short line, such as "Linux · Nearby" or "Linux · last seen yesterday". Its ID is in its menu, and its address and connection type are in "Details".
- About has only the version and "Copy version info".
- Sharelink can install new versions itself, after you tap "Update". It shows the progress, continues after a lost connection, and checks the file before it uses it. On computers, the old version comes back if the new one does not start. On Android, the system asks you first. The first update that works this way is the one after this version.
- With "Connect by address" on for both, a computer in the hotspot of a paired phone finds that phone without a typed address.
- Not tried on real devices yet: everything new in this version. It was tested automatically on Linux, Windows, macOS and in an Android emulator.

## 0.1.6 (2026-12-28)

- A calmer look, the same on all systems: grey surfaces and one blue accent instead of teal, in light and dark.
- Settings has "Theme", with System, Light and Dark. Until you choose one, Sharelink follows your system.
- If pairing cannot connect, Sharelink tries once more by itself before it shows an error.
- On Android, the progress in a transfer's notification changes every 5 seconds instead of every second. A tap on "Pause" or "Cancel" should get lost less often.
- A transfer whose connection is lost, or whose other device closes the app, says "Interrupted" and how far it got. When it starts again, both devices show at once what was kept, instead of 0 B.
- Both devices show the same progress: what the receiving one has stored. The sending one used to be ahead, sometimes by many MB. Both devices need this version for that. With older versions, transfers work as before.
- The receiving device has a button to continue a paused or interrupted transfer. If the other device is not there, it waits for it. It cannot continue what was paused on the other device. Both devices need this version for that.
- When you close Sharelink on a computer, the other device sees at once that a transfer was interrupted.
- The app is smaller on every system, both to download and once installed, most of all on macOS.
- The macOS app is only for Macs with Apple silicon (M1 or later) and no longer runs on Intel Macs. Older versions contained a copy for Intel that was never tested.

## 0.1.5 (2026-12-27)

- Sending no longer mistakes the short Wi-Fi pauses of a phone that saves power for a full network, which could make transfers very slow. The device that sends needs this version.
- Diagnostics shows for each transfer the connection type, speed and delay, and whether this device, the other one or the network holds it up. It can be copied as text.
- On Android, files offered to you are in the notifications, with buttons to accept and decline them. A running transfer shows its progress there, with buttons to pause and cancel it. Sharelink explains this before Android asks to allow notifications.
- On Linux, Windows and macOS, Settings is a page in the window instead of a popup, with its options in groups. Each change is saved at once.
- Sharelink has its own icon on every system, also as a themed icon on Android 13 and newer. On Linux, run the install command again to get it in the application menu.
- After pairing a device again, for example because it was installed anew, Sharelink offers to replace its old entry. It never does so by itself.
- Each device shows a short ID, which tells devices with the same name apart, and "Remove all offline devices" is in the menu of a device.
- Devices nearby are at the top of the list, then the others, with the one seen last first. The list never moves while you touch it or have a menu open.
- Transfers show their progress with two decimals, such as 19.90%, in digits that do not shake. Showing it takes less work.
- If pairing does not work, the reason is always in view. On a phone, it could be above the visible part, so that "Pair" seemed to do nothing.
- Screen readers such as TalkBack read the pairing link field, nearby devices and settings one by one. Before, they took a whole card for one button or field.

## 0.1.4 (2026-12-26)

- Settings: rows no longer run into "Cancel" and "Save". The buttons stay below a line while the settings scroll, also in small windows, with large text, and on phones held sideways.
- A new look, the same on all systems: clearer colors in light and dark, cards that stand out, and the accent color on the main actions. A device that is there has a full green dot and a green status, and one that is not has an empty ring.
- Empty lists say what to do next.
- "Diagnostics" says for each paired device whether this device hears it, and what may be the reason if not. Opened on both devices, it shows which side does not hear the other.

## 0.1.3 (2026-12-25)

- Devices see each other again soon after a phone returns to Sharelink. Before, the phone could show a computer as nearby while the computer showed "Not seen nearby", for up to 15 minutes.
- You can look for devices again: with a button on computers, and by pulling the list down on Android.
- Sharelink tells you when there is a new version. It asks GitHub at most once a day, when the app starts, and only after you have seen the notice about it. GitHub sees your IP address and the time, but nothing about your device. You can turn this off, or check yourself in Settings. "Download" opens the release page: check the file against the SHA256SUMS there. Sharelink never downloads or installs anything itself.
- Android: pair by scanning the QR code on the other device. The app asks for the camera only when you choose "Scan QR", and neither stores nor sends what it sees.
- "Can't see your device?" explains what to check: the network, firewalls, and Wi-Fi that keeps devices apart.
- For networks where paired devices do not find each other, Settings has the option "Connect by address". It is off unless you turn it on. Sharelink then always uses UDP port 29417, and you can type in the address of a paired device. Only paired devices can connect, as always.
- Settings has a "Diagnostics" view, which helps to find out why a device is not seen.
- Android: when the system replaces the app's screen, for example after a change of the theme, files sent to the phone no longer end up waiting for an answer that no screen asks for.

Not tested on real devices yet, only automatically:

- Scanning a QR code with a phone's camera. The Android emulator shows a test picture, not a real code.
- "Connect by address" between two devices, on a network where they do not find each other.
- Devices seeing each other again after a phone returns to Sharelink, and looking for devices again.
- "Check now" and "Download" of the update check on Windows, macOS and Android.
- From earlier versions, on Android: transfers with the screen off, sharing files from other apps, and sending folders.

## 0.1.2 (2026-12-25)

- Android: 0.1.1 can hang on the first start on some Android devices. This is fixed in 0.1.2.

## 0.1.1 (2026-12-25)

- Transfers show speed, time left and how the devices are connected. The history can be searched, and a received file can be shown in its folder.
- Device cards show who is online, when a device was last seen, and its system and version.
- Paired devices see a new name after the next connection, and are told when they are removed.
- The app shows its exact version and build.
- A single lost packet no longer slows a transfer down.
- A file that has arrived is shown as finished once it is in place, and is not received a second time after a lost connection.
- Android: this is the first version with a lasting signing key. Remove any older version first, then pair again. Later versions install over this one.
