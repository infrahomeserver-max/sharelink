# Approved dependencies

What the owner has approved, and when. Dependencies from before 2026-12-21 are in [SPEC.md](SPEC.md), section 3.3. `cargo deny` checks licenses and advisories, with the rules in `deny.toml`.

| Dependency | License | Purpose | Brings or contacts | Approved | State |
|---|---|---|---|---|---|
| cargo-deny 0.21.0 | MIT OR Apache-2.0 | License and advisory check, in CI and `.toolchain/` only | Reads the advisory list from github.com | 2026-12-21 | In use |
| fs4 1.1.1 | MIT OR Apache-2.0 | Free disk space | rustix, linux-raw-sys, windows-sys, windows-link | 2026-12-21 | In use |
| mdns-sd 0.23.1 | Apache-2.0 OR MIT | Discovery records without a fixed device ID | flume, if-addrs, socket-pktinfo, spin (all MIT, or MIT with a choice). Local multicast only. Replaces iroh-mdns-address-lookup and swarm-discovery | 2026-12-21 | In use |
| windows-sys 0.61.2 | MIT OR Apache-2.0 | Encrypts the device key on Windows (DPAPI). Used only by `sharelink-seal` | windows-link. Both were already in the build. Contacts nothing | 2026-12-24 | In use |
| netdev 0.48.1 | MIT | Tells Wi-Fi from cable on this device's own network interfaces. Used only by `sharelink-net` | Nothing new: it was already in the build through iroh's `netwatch`. Contacts nothing | 2026-12-24 | In use |
| Host `api.github.com` | - | Update check: asks for the newest release | Shows GitHub the IP address, the time, and that it is Sharelink. Off by default, at most once a day, or when the user taps "Check now" | 2026-12-24 | Approved, not built yet |
| keyring 4.2.0 | MIT OR Apache-2.0 | Private key in the system's credential store | - | 2026-12-21, withdrawn 2026-12-24 | Never added. See [ADR 0001](adr/0001-device-key-storage.md) |
