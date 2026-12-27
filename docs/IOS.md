# Sharelink on iOS: what it would take

Notes for later, from December 2026. **There is no iOS version, and none is promised.** Nothing here has run on an iPhone.

## Short answer

- The shared part (Rust core and Flutter screens) is meant to build for iOS. `.github/workflows/ios.yml` checks that, without an Apple account. See [the check](#the-check).
- **Discovery needs new code.** It sends its own mDNS packets, and Apple allows multicast only to apps with a special permission. Apple's own Bonjour interface needs no such permission.
- **Transfers stop soon after the user leaves the app.** iOS has nothing like Android's foreground service. Resume, which we have, matters more there.
- Putting it on other people's iPhones needs a paid Apple account.

## What is needed

| Part | State | What is missing |
|---|---|---|
| Rust targets | `aarch64-apple-ios` for iPhones, `aarch64-apple-ios-sim` and `x86_64-apple-ios` for the simulator | They must be in `crates/sharelink-bridge/rust-toolchain.toml` once iOS is a real target. Until then only the check adds them, so that other builds do not download them |
| Flutter project | `app/ios` does not exist | `flutter create --platforms=ios`, on a Mac with Xcode. Flutter 3.50 supports iOS 15 and newer |
| Start of the app | Everything but Android starts like a computer (`main.dart`) | A start of its own, with folders from iOS |
| Settings, screens | The settings page is for every system but Android | Nothing known. To be checked with a notch and the on-screen keyboard |
| Discovery | `mdns-sd`, with its own multicast | See [Local network](#local-network) |
| Private key | A file that only this user can open (`key.rs`) | Sealing with the iOS keychain, as Android does with its keystore. Touches key storage, so the owner decides |
| QR scanner | Android only (`AndroidCamera`) | A camera view with AVFoundation. The reading of the code in Rust can stay |
| Choosing files | `file_selector` has an iOS part | Photos need another picker |
| Received files | Saved to a folder | See [Files](#files) |
| Opening pages and folders | `show.rs` starts other programs, which iOS forbids | A call to iOS, as on Android |
| Icon | `assets/icon/sharelink-icon-square-1024.png` | Nothing. iOS rounds the corners itself |

### Local network

- The first connection to a local address makes iOS ask the user. The app needs a text for that in `Info.plist` (`NSLocalNetworkUsageDescription`), for example: "Sharelink finds your other devices on this network and sends files to them." If the user refuses, nothing works, so the app must explain how to turn it on in the iOS settings. The simulator never asks, so this needs a real iPhone. [Apple, TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
- Bonjour services that the app announces or looks for must be listed (`NSBonjourServices`): `_sharelink._udp`.
- Sending or receiving multicast needs the permission [`com.apple.developer.networking.multicast`](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.networking.multicast), which Apple grants on request. `mdns-sd` does exactly that.
- **Recommended:** use Apple's Bonjour interface (`dns_sd` or Network.framework) on iOS. It is part of the system, so it is no new dependency, and TN3179 asks for the multicast permission only for uncommon uses of it. The records would stay as they are, so other devices would notice no difference. To be checked: whether it can change the record's random name every 15 minutes, as `discovery.rs` does.
- "Connect by address" uses no multicast, so it should work before discovery does. That makes it the way to test the first version.

### Camera

`NSCameraUsageDescription` in `Info.plist`, for example: "Sharelink uses the camera only to read the pairing code." iOS asks at the first use, which is after a tap on "Scan QR", as on Android. Typing the code in works without it.

### Background

- iOS suspends an app soon after the user leaves it. An app can ask for a little more time, up to about 30 seconds. Then the connection dies, and the transfer has to resume later.
- From iOS 26 on, [`BGContinuedProcessingTask`](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask) lets work go on that the user started in the app. iOS shows its progress, the user can stop it, and iOS can end it at any time. Developers report that it is not reliable yet. Worth a test, but not something to build on.
- An iPhone cannot be offered files while Sharelink is closed. Notifications for that would need Apple's push service and a server, which contradicts the design.
- So: keep the screen on during a transfer, say clearly that the app must stay open, and resume without asking.

### Files

- Sending from other apps: a share extension, which is a small program of its own in the app.
- Receiving: into the app's Documents folder. With `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` in `Info.plist`, it shows in the Files app under "On My iPhone".
- Pictures into Photos: `NSPhotoLibraryAddUsageDescription`, asked for only when the user wants it.

## What is free, and what is not

| Way | Cost | Limits |
|---|---|---|
| Build, and run in the simulator | Free, no account | Needs a Mac. No camera, and no local network question |
| Own iPhone, with Xcode and a free Apple account | Free | [Apple's limits](https://developer.apple.com/support/compare-memberships/): the app stops working after 7 days and must be installed again, 3 apps per device, 3 devices |
| AltStore or SideStore, with a free Apple account | Free | The same: signed again every 7 days, which AltStore can do by itself, and [3 apps](https://faq.altstore.io/altstore-classic/your-altstore). Each user needs a computer to set it up. We would only offer an unsigned file |
| TestFlight | [Apple Developer Program, 99 USD a year](https://developer.apple.com/programs/) | For testers that are invited. Builds expire |
| App Store | The same | Apple reviews each version |

Not found out: whether Apple gives the multicast permission to a free account. Assume not, which is one more reason for Apple's own Bonjour interface.

## The check

`.github/workflows/ios.yml` runs only by hand: on GitHub under Actions, choose iOS, then "Run workflow". It uses one Mac, signs nothing and publishes nothing. No other job waits for it, and pushes and releases do not start it.

1. The Rust core compiles for `aarch64-apple-ios` and `aarch64-apple-ios-sim`.
2. The app builds for the simulator, with an iOS project that Flutter creates for that run, and contains the Rust core.

**Result so far: none. It has not run yet.** It says nothing about whether the app works, only that it builds.

## Steps for the day there is an account

1. Run the check, and fix what fails.
2. Create `app/ios` with `flutter create --platforms=ios`, add the targets to `rust-toolchain.toml` and the icon with `scripts/icons.sh`. Commit it without a team ID or any signing.
3. Give iOS its own start in `main.dart`: data folder, received files in Documents, name of the device.
4. Add the texts to `Info.plist`: local network, Bonjour service, camera.
5. Install it on one iPhone with Xcode. Pair by typing the code in, turn on "Connect by address" on both, and send a file each way.
6. Add discovery with Apple's Bonjour interface. Tests first, with the same records as today.
7. Seal the private key with the keychain. Ask the owner first.
8. Keep the screen on during transfers, resume when the app is opened again, and test leaving the app in the middle.
9. Add the QR scanner, then the share extension.
10. Decide on the way to users. For TestFlight and the App Store: join the Developer Program, put the certificate and profile into GitHub's secrets (the owner does that), and add a signing job. Encryption has to be declared to Apple for each app.
11. Only then mention iOS in the README.
