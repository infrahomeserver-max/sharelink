# ADR 0001: Where the device key is stored

- **Status:** proposed, 2026-12-24. Research only. No code or dependency has changed.
- **Decides:** how SPEC 5.1 is met on each platform.
- **Needs from the owner:** answers to the questions at the end.

## Summary

Keep `device.key` as a file, and let the operating system encrypt its contents where that helps:

| Platform | Proposal | New crates |
|---|---|---|
| Android | Encrypt the file with an Android Keystore key | None |
| Windows | Encrypt the file with DPAPI | None in the build, but `windows-sys` becomes a direct dependency |
| macOS | Keep the file until releases are signed with a Developer ID, then decide again | None |
| Linux | Keep the file with mode 0600 | None |

Do not add `keyring` 4.2.0, although it was approved on 2026-12-21. On Windows it breaks a rule in our own spec (see option B).

## Today

- The key is 32 raw bytes in `device.key`, in the app's data folder (`crates/sharelink-core/src/store.rs`). On Linux and macOS the mode is 0600. On Windows the file has whatever permissions it inherits from `%LOCALAPPDATA%`. On Android it is in private storage that backups leave out.
- SPEC 5.1 asks for the OS credential store on desktop, and a Keystore-encrypted key on Android. Neither is built.
- iroh needs the raw key in memory to run TLS. So no option here can keep the key out of our own process. The store only protects it at rest.

## What a better store can and cannot do

SPEC 4.3 already excludes a device that is compromised, or unlocked in an attacker's hands. What remains:

| Threat | 0600 file | OS-encrypted |
|---|---|---|
| Another user of the same computer | Protected on Linux and macOS | Protected |
| A copy of the file in a backup, a synced folder or a support archive | **Exposed** | Protected, unless the OS secrets are copied too |
| A stolen disk without disk encryption | **Exposed** | Depends on the strength of the login password (desktop) |
| Another program running as the same user | Exposed | Mostly still exposed, see below |
| Root or administrator | Exposed | Exposed |

The main gain is against stray copies of the file. A thief of the key can impersonate the device until its peers unpair it, but cannot read recorded sessions (SPEC 4.2).

The new risk is **losing** the key. The device then has a new identity, and every pairing must be made again.

## Options

### A. Keep the file everywhere

No new code, no way to lose the key, works without a desktop session. Does not meet SPEC 5.1, and stray copies stay usable.

### B. `keyring` 4.2.0 on desktop, as approved

- **Windows: the key could roam.** Its Windows store creates credentials with Enterprise persistence by default. Microsoft describes these as visible to the same user on other computers, if the account roams. SPEC 5.1 says keys are never synced. The crate's simple `v1` interface has no setting for this (checked in the source: `Entry` takes only a service and a user name).
- Its own documentation tells applications that want control over stores to use `keyring-core` and single store crates instead.
- **Linux:** adds 44 crates that we do not have now, mostly for D-Bus. All are MIT or Apache-2.0.
- **Windows and macOS:** adds 3 crates each.
- **Android:** not covered by the `v1` interface.

### C. `keyring-core` with single store crates

Fixes the roaming problem, since `windows-native-keyring-store` accepts `persistence = local`. Linux still needs nearly all of the extra crates. The macOS limits below still apply.

### D. A file that the OS encrypts (proposed)

The file stays where it is. Only its contents change, to a version byte and the encrypted key. One pattern serves Windows and Android, and the rest of the code does not notice.

## Platform findings

### Android: Keystore

- Keystore has no Ed25519 in its documented algorithms, so it cannot hold our key itself. An AES-256-GCM key in Keystore encrypts ours instead. This is what SPEC 5.1 already describes.
- It uses platform APIs only. The Jetpack library for this, `security-crypto`, is deprecated, and Google recommends using Keystore directly.
- **Do not** set `setUnlockedDeviceRequired`. A transfer must run with the screen off, and Google warns of bugs with it on Android 12 to 14, including deleted keys.
- **Do not** require user authentication. Such keys are destroyed when the user removes the screen lock.
- **Do not** ask for StrongBox. Google says most apps do not need it, and not all devices have it.
- **Risk:** developers report keys that disappear after updates on some phones. These are forum reports, not confirmed by Google, but the app must handle it.

### Windows: DPAPI

- `CryptProtectData` ties the data to the user's logon. Normally only the same user on the same computer can decrypt it. The exception is a roaming profile, but `%LOCALAPPDATA%` is not part of one.
- `windows-sys` is already in our build through other crates. Calling it directly needs a small `unsafe` block, which our rules allow for OS bindings.
- `CRYPTPROTECT_LOCAL_MACHINE` must not be set: any user of the computer could then decrypt the key.
- **Unknown:** Microsoft's page does not say what happens after a password reset by an administrator. Test this before relying on it.
- Neither DPAPI nor Credential Manager is documented as protecting against other programs of the same user. We assume they do not.

### macOS: wait for signing

- There are two keychains. Apple recommends the **data protection keychain** and says the older file-based one is "on the road to deprecation".
- The data protection keychain needs entitlements authorized by a provisioning profile, so it needs an Apple Developer account. Apple says this does not suit plain command-line tools, so our CLI would need another way.
- The **file-based keychain**, which `keyring` uses, recognises a program by its signature. According to Apple support staff, an ad-hoc signature is not stable, so macOS cannot tell that an update is the same app. Our builds have no Developer ID, so users would probably be asked for permission after every update.
- A prompt that appears after every update teaches people to approve prompts without reading them. That is worse than the file.

### Linux: keep the file

- GNOME's documentation says any program of the same user can read an unlocked keyring, and that this is intended. With automatic login, the keyring may be locked at start, or have no password at all.
- A locked keyring makes the store ask the user, which can happen at every start. Minimal desktops, servers and WSL may have no keyring, so the file is needed as a fallback anyway.
- So 44 crates and a possible prompt buy protection only for stray copies of the file. We think this is not worth it.

## Rules for any option

1. **Never replace a key silently.** Create one only if there is no `device.key` at all. If the file exists but cannot be decrypted, stop, say so, and let the user choose to start over with a new identity. The current code already behaves this way for a damaged file.
2. **Migrate without a gap:** encrypt, write to a temporary file, flush, read back, decrypt, compare the device ID, then rename over the old file. A crash at any point leaves a usable key.
3. **Same file name.** An older version then reports a damaged file instead of creating a new identity.
4. An overwritten key may survive on an SSD or in old backups. Migration does not make an exposed key safe again. Only a new identity does.
5. Tests come first, as for all key storage: a failed decrypt, a cut-off file, a crash at each step of the migration, and a downgrade.
6. Clear our own temporary copies of the raw key from memory after use.

## If this is accepted

- SPEC 5.1 changes for Linux and macOS, and the format of `device.key` is written down.
- `keyring` is removed from SPEC 3.3 and `DEPENDENCIES.md`. `windows-sys` is added as a direct dependency.
- `scripts/e2e.sh` and the smoke tests still find `device.key`, since its name and place stay the same.
- DPAPI can be tested in CI on Windows. Keystore needs the emulator in CI, and real phones **[HW]**.

## Not covered

- The `devices` file holds a discovery key for each pair, in plain text. A thief could use them to recognise our devices on a network, but not to impersonate them. If we encrypt `device.key`, the same method could cover this file. This needs its own decision.
- Moving an identity to a new device. SPEC 5.1 rules out exporting keys.

## Questions for the owner

1. **Accept option D?** Recommended: yes.
2. **Is a 0600 file enough on Linux,** which would relax SPEC 5.1? Recommended: yes.
3. **May `windows-sys` (MIT OR Apache-2.0) become a direct dependency,** and `keyring` lose its approval? Recommended: yes to both.
4. **Will there be an Apple Developer account?** If so, macOS should use the data protection keychain from the first signed release.

## How sure we are

- **Checked in source code:** the defaults and options of `keyring` 4.2.0 and its store crates, and the number of new crates, compared by name with our current build.
- **From official documentation:** Keystore, DPAPI, Credential Manager persistence, and Apple's TN3137.
- **From search summaries only:** what Apple staff say about ad-hoc signatures, GNOME's position, and the reports of lost Keystore keys. Apple's forum refused our requests, so those threads were not read in full.
- **Our own conclusions:** that macOS would ask after every update, and that same-user programs can read Windows secrets. Neither was tested.

## Sources

- Android: [Keystore](https://developer.android.com/privacy-and-security/keystore), [key options](https://developer.android.com/reference/android/security/keystore/KeyGenParameterSpec.Builder), [algorithms](https://developer.android.com/reference/android/security/keystore/KeyProperties), [security-crypto releases](https://developer.android.com/jetpack/androidx/releases/security), [backup](https://developer.android.com/identity/data/autobackup)
- Lost Keystore keys: [Tink issue 504](https://github.com/google/tink/issues/504), [Samsung forum](https://forum.developer.samsung.com/t/unrecoverablekeyexception-after-software-or-security-updates/5917)
- Windows: [CryptProtectData](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata), [CREDENTIALW](https://learn.microsoft.com/en-us/windows/win32/api/wincred/ns-wincred-credentialw)
- macOS: [TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains), [ad-hoc signatures and updates](https://developer.apple.com/forums/thread/795739)
- Linux: [GNOME Keyring security FAQ](https://wiki.gnome.org/Projects/GnomeKeyring/SecurityFAQ), [security philosophy](https://wiki.gnome.org/Projects/GnomeKeyring/SecurityPhilosophy)
- Crates: [keyring 4.2.0](https://docs.rs/crate/keyring/4.2.0), [Windows store](https://docs.rs/windows-native-keyring-store/latest/), [Apple store](https://docs.rs/apple-native-keyring-store/latest/), [Secret Service store](https://docs.rs/zbus-secret-service-keyring-store/latest/)
