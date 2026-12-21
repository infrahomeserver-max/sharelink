# Approved dependencies

What the owner has approved, and when. Dependencies from before 2026-12-21 are in [SPEC.md](SPEC.md), section 3.3. `cargo deny` checks licenses and advisories, with the rules in `deny.toml`.

| Dependency | License | Purpose | Brings or contacts | Approved | State |
|---|---|---|---|---|---|
| cargo-deny 0.21.0 | MIT OR Apache-2.0 | License and advisory check, in CI and `.toolchain/` only | Reads the advisory list from github.com | 2026-12-21 | In use |
| fs4 1.1.1 | MIT OR Apache-2.0 | Free disk space | rustix, linux-raw-sys, windows-sys, windows-link | 2026-12-21 | In use |
| mdns-sd 0.23.1 | Apache-2.0 OR MIT | Discovery records without a fixed device ID | flume, if-addrs, socket-pktinfo, spin (all MIT, or MIT with a choice). Local multicast only. Replaces iroh-mdns-address-lookup and swarm-discovery | 2026-12-21 | In use |
| keyring 4.2.0 | MIT OR Apache-2.0 | Private key in the system's credential store | To be checked when added | 2026-12-21 | Not added yet |
