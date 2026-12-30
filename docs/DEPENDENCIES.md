# Approved dependencies

What the owner has approved, and when. Dependencies from before 2026-12-21 are in [SPEC.md](SPEC.md), section 3.3. `cargo deny` checks licenses and advisories, with the rules in `deny.toml`. It also refuses `openssl`, `openssl-sys` and `native-tls` on every platform. `openssl-probe`, which iroh brings, only looks for certificate folders and has no OpenSSL in it.

| Dependency | License | Purpose | Brings or contacts | Approved | State |
|---|---|---|---|---|---|
| cargo-deny 0.21.0 | MIT OR Apache-2.0 | License and advisory check, in CI and `.toolchain/` only | Reads the advisory list from github.com | 2026-12-21 | In use |
| fs4 1.1.1 | MIT OR Apache-2.0 | Free disk space | rustix, linux-raw-sys, windows-sys, windows-link | 2026-12-21 | In use |
| mdns-sd 0.23.1 | Apache-2.0 OR MIT | Discovery records without a fixed device ID | flume, if-addrs, socket-pktinfo, spin (all MIT, or MIT with a choice). Local multicast only. Replaces iroh-mdns-address-lookup and swarm-discovery | 2026-12-21 | In use |
| windows-sys 0.61.2 | MIT OR Apache-2.0 | Encrypts the device key on Windows (DPAPI). Used only by `sharelink-seal` | windows-link. Both were already in the build. Contacts nothing | 2026-12-24 | In use |
| netdev 0.48.1 | MIT | Tells Wi-Fi from cable on this device's own network interfaces. Used only by `sharelink-net` | Nothing new: it was already in the build through iroh's `netwatch`. Contacts nothing | 2026-12-24 | In use |
| Host `api.github.com` | - | Update check: asks for the newest release | Shows GitHub the IP address, the time, and that it is Sharelink. On by default after a notice at the first start, at most once a day, or when the user taps "Check for updates". For this feature only | 2026-12-24, changed 2026-12-25 | In use |
| reqwest 0.13.5 | MIT OR Apache-2.0 | HTTPS request of the update check. Used only by `sharelink-core` | Nothing new: it was already in the build through iroh, with the same features. Contacts only `api.github.com` | 2026-12-25 | In use |
| webpki-roots 1.0.12 | CDLA-Permissive-2.0 | Root certificates for that request | Nothing new: it was already in the build through iroh. Data only | 2026-12-25 | In use |
| serde_json 1.0.157 | MIT OR Apache-2.0 | Reads GitHub's answer | New: serde_json and zmij 1.0.23 (MIT). itoa, memchr, serde and serde_core were already in the build | 2026-12-25 | In use |
| rustls 0.23.49 | Apache-2.0 OR ISC OR MIT | Gives reqwest its encryption and certificates, as the owner asked for rustls only | Nothing new: it was already in the build through iroh and reqwest, with the same features | 2026-12-25, as part of the update check | In use |
| rqrr 0.11.0 | (MIT OR Apache-2.0) AND ISC | Finds and reads the pairing QR code in a camera picture, on Android | New: rqrr, and g2p, g2gen and g2poly 1.2.2 (all MIT/Apache-2.0). lru was already in the build. Without its default feature, which reads image files. Contacts nothing | 2026-12-25 | In use |
| Android Camera2 (`android.hardware.camera2`) | Apache-2.0, as part of Android | Camera pictures for the QR scanner | Not a library: it is part of every Android since API 21, and the app needs API 29. Adds nothing to the app but the `CAMERA` permission, which is asked for only after a tap on "Scan QR". Pictures stay in memory and are neither stored nor sent | 2026-12-25 | In use |
| actions/cache 6.1.0, commit `55cc8345863c7cc4c66a329aec7e433d2d1c52a9` | MIT | Keeps compiled libraries between CI runs. In CI only, not in the app | GitHub's own cache storage. Only a push to `main` writes, and a tag run neither reads nor writes it, so a release is built from scratch | 2026-12-28 | In use |
| Host `github.com` | - | Downloads an update: `SHA256SUMS` and the one file for this system | Shows GitHub the IP address, the time, the file's name, and that it is Sharelink. Only after a tap on "Update". For this feature only | 2026-12-31 | In use |
| Host `release-assets.githubusercontent.com` | - | GitHub's storage, where it sends each of these downloads | The same as above. Any other host is refused | 2026-12-31 | In use |
| Android permission `REQUEST_INSTALL_PACKAGES` | - | Installs an update of this app, with Android's own question before each one | Asked for only after a tap on "Update", with an explanation first | 2026-12-31 | In use |
| sha2 0.11.3 | MIT OR Apache-2.0 | Compares a downloaded update with `SHA256SUMS`. Used only by `sharelink-core` | Nothing new: it was already in the build through iroh. Contacts nothing | 2026-12-31 | In use |
| keyring 4.2.0 | MIT OR Apache-2.0 | Private key in the system's credential store | - | 2026-12-21, withdrawn 2026-12-24 | Never added. See [ADR 0001](adr/0001-device-key-storage.md) |
