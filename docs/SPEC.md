# Sharelink specification

Status: draft 2, 2026-12-20. Implementation has started. See PLAN.md for progress. Items marked **[verify]** are assumptions to prove in the named phase.

## 1. Summary of decisions

| Topic | Decision | Differs from the proposal? |
|---|---|---|
| Core and UI | Rust core, Flutter UI through flutter_rust_bridge | No |
| Transport | iroh 1.x, behind a thin internal interface | Chosen over quinn |
| Encryption | TLS 1.3 inside QUIC, as iroh provides it. No Noise layer | Narrowed to one |
| File transfer | Our own chunk protocol, not iroh-blobs | New |
| Pairing by QR | QR carries public key and a one-time secret. Works nearby and remotely | Extended |
| Pairing by 6-digit code | Nearby only. Both screens show it and the users compare | Changed |
| Internet rendezvous | No separate server in v1. The relay is enough | Simplified |
| Relay scaling | Many relays with distinct URLs, not one load-balanced hostname | Changed |
| Wi-Fi Direct | Android to Android only. Android hotspot for Android to desktop | Changed |
| Bluetooth | Discovery and setup. Data fallback only for small items | Narrowed |
| Path choice | Prefer by path class, then latency. No speed tests | Changed |
| Parallel streams | Used, but not as a speed trick | Clarified |

## 2. Requirements

### 2.1 Functional

- F1. Send files and folders between two paired devices on Linux, Windows, macOS and Android.
- F2. Pair once. Later connections need no user action beyond choosing the device.
- F3. Find the peer on the same network, nearby, or over the internet, without the user choosing how.
- F4. Use the best available path and move to a better one during a transfer.
- F5. Resume after a lost network, a closed app, a crash or a reboot.
- F6. The receiver approves incoming transfers, or marks a peer as always accepted.
- F7. Unpair a device. It can no longer connect.

### 2.2 Non-functional targets

These are targets to measure, not measured results.

- N1. Same-network throughput: at least 80% of single-stream `iperf3` TCP on the same link, up to 1 Gbit/s.
- N2. Paired devices on the same network connect within 1 second (p95), and within 3 seconds over the internet.
- N3. After a clean interruption, at most the chunks in flight are sent again.
- N4. Memory use does not grow with file size, apart from about 33 bytes per chunk for its hash (about 3 MB for a 100 GB file).
- N5. A 100 GB file and a folder of 100,000 small files both complete.

### 2.3 Out of scope for v1

iOS, browsers, group transfers, folder sync, accounts, cloud storage, and delivery while the peer is offline.

## 3. Library evaluation (checked 2026-12-20)

### 3.1 iroh against quinn

| | iroh 1.7.0 (2026-12-10) | quinn 0.11.12 (2026-09-14) |
|---|---|---|
| License | MIT OR Apache-2.0 | MIT OR Apache-2.0 |
| Minimum Rust | 1.91 | 1.85 |
| QUIC engine | noq 1.7.0, n0's fork of quinn | quinn |
| Multipath, live migration | Yes, several paths in one connection | We found no multipath support |
| NAT hole-punching | Built in | We would write it |
| Relay client and server | Built in, self-hostable | We would write both |
| Peer identity | Ed25519 public key, authenticated in TLS | We would configure it |
| Stability | 1.0 on 2026-06-15, with wire stability within a major version | Still 0.x |

**Decision: iroh.** Hole-punching, relaying and path migration are the hardest part of this project, and quinn leaves all three to us.

Costs we accept:

- **Pace.** Only the newest minor release gets patches, so we must upgrade regularly. A major version gets full support for one year.
- **Single vendor.** noq and iroh both come from n0. Both are permissively licensed, so a fork is possible but expensive.
- **n0's servers by default.** The default preset publishes to n0's DNS service and uses n0's public relays. Those relays are rate-limited, carry no uptime guarantee, and are described as suitable for development and testing. We use `presets::Minimal` and name our own relays, so no n0 host is contacted.
- **Unstable parts.** Custom transports and custom path selection are behind an unstable feature flag. v1 must not need them.
- **No published audit found.** iroh's documentation pages we read do not mention one.

All iroh types stay inside one crate (`sharelink-net`), so a replacement would not touch the transfer, pairing or UI code.

### 3.2 iroh-blobs: not used

iroh-blobs 0.105.0 does BLAKE3-verified transfer, but its README says the current version is not production quality. It recommends 0.35, which predates iroh 1.0. Its content-addressed store would also sit between us and writing straight to the destination. Our protocol in section 7 is small. Revisit for group transfers.

### 3.3 Proposed dependencies

Each is confirmed with the owner in the phase that first needs it. Those for Phases 4 and 6 are not added yet.

| Crate | Version seen | License | Purpose | Phase |
|---|---|---|---|---|
| iroh | 1.7.0 | MIT OR Apache-2.0 | Transport, encryption, relay client | 1 |
| tokio | 1.54.2 | MIT | Async runtime, required by iroh | 1 |
| blake3 | 1.8.9 | CC0-1.0 OR Apache-2.0 | Chunk and file hashes | 1 |
| prost | 0.14.6 | Apache-2.0 | Control message encoding. Messages are declared in Rust, so `protoc` is not needed | 1 |
| clap | 4.6.10 | MIT OR Apache-2.0 | Command-line arguments | 1 |
| mdns-sd | 0.23.1 | Apache-2.0 OR MIT | Private discovery records | 2 |
| windows-sys | 0.61.2 | MIT OR Apache-2.0 | Encrypting the device key on Windows (section 5.1). Already required by others | 2 |
| getrandom | 0.4 | MIT OR Apache-2.0 | Random nonces and secrets. Already required by iroh | 2 |
| iroh-relay | 1.7.0 | MIT OR Apache-2.0 | Relay server, run separately | 4 |
| n0-future | 0.3 | MIT OR Apache-2.0 | Reading iroh's discovery stream. Already required by iroh | 5 |
| flutter_rust_bridge | 2.13.0 | MIT | UI bridge, in Rust and Dart, with its code generator | 5 |
| flutter_rust_bridge_hooks (Dart) | 2.13.0 | MIT | Builds the Rust core as part of the app build. Uses native_toolchain_rust 1.1.2 (MIT) | 5 |
| file_selector (Dart) | 1.1.0 | BSD-3-Clause | System file and folder pickers | 5 |
| qr (Dart) | 4.0.1 | BSD-3-Clause | Computes the QR code. The app draws it | 5 |
| fs4 | 1.1.1 | MIT OR Apache-2.0 | Free disk space. Brings rustix, linux-raw-sys and windows-sys | 3 |
| btleplug | 0.13.6 | MIT/Apache-2.0/BSD-3-Clause | BLE scanning (central role only) | 6 |

**Rejected on license:** iroh-ble-transport 0.6.0 and its backend blew 0.6.2 are AGPL-3.0-or-later. Using them would require Sharelink to be AGPL-compatible, or a commercial license. See open question 1.

## 4. Threat model

### 4.1 What we protect

File contents, file names and sizes, device private keys, and the list of paired devices.

### 4.2 Attackers and outcomes

| Attacker | Outcome we require |
|---|---|
| Passive listener on Wi-Fi or the internet | Learns addresses, timing, volume, and the ID of the device being connected to (see 6.1) |
| Active attacker on the network | Cannot read, alter, or impersonate. Can block traffic |
| Relay operator, or a stolen relay | Sees ciphertext and metadata: device IDs, IP addresses, times, volumes |
| Someone nearby during pairing | One guess per attempt at a 6-digit code, with attempts limited |
| A paired device that turns hostile | Cannot write outside the receive folder, overwrite files, or exhaust the disk unnoticed |
| Someone who later steals a device key | Cannot decrypt recorded past sessions. Can impersonate that device until peers unpair it |

### 4.3 Not protected

- A device that is already compromised, or unlocked in an attacker's hands.
- Traffic analysis. A relay operator can see which device IDs talk to each other.
- Denial of service by someone who controls the network.
- Malicious file contents. We mark received files as downloaded where the OS supports it, and never open them.

## 5. Identity, pairing and encryption

### 5.1 Device identity

Each installation creates one Ed25519 key pair. The public key is the device ID and the iroh endpoint ID.

The private key is in the file `device.key` in the data folder. The reasons are in [ADR 0001](adr/0001-device-key-storage.md).

| System | Contents of the file | Protection |
|---|---|---|
| Android | Sealed: byte 1, 12-byte IV, encrypted key, 16-byte tag | AES-256-GCM with a key that never leaves Android Keystore. The file is in a folder that Android leaves out of backups |
| Windows | Sealed: byte 1, then the output of DPAPI | Only this Windows user can decrypt it |
| Linux, macOS | The 32 bytes of the key | File mode 0600, in a folder with mode 0700. macOS is decided again in Phase 7 |

- **Creating:** the file is written under a temporary name, read back and checked, and then renamed. A lock file keeps two programs from creating a key at the same time.
- **Android can replace the app's screen** in the same process while the key is loaded. The new start then ends the old one, which releases the lock without changing the key file. The old screen can no longer replace the key in Keystore.
- **Older versions** wrote the plain 32 bytes on every system. On Android and Windows, such a key is sealed at the next start, and the plain file is replaced in the same step. If sealing fails, the app does not start, says why, and leaves the file as it is.
- **Permissions** are checked at every load on Linux and macOS. A key or folder that group or others can access is refused, not repaired, since the key may no longer be secret. The one exception is the folder, which is set to 0700 when the program starts, because older versions left it open. A folder with other files and no key is left alone and refused.
- **An unreadable key is never replaced without asking.** The app says that this device must be paired again, and offers to try again or to start over. Starting over deletes the key, the paired devices and the list of unfinished sending, and creates a new identity. In the command-line tool this is `sharelink start-over`.
- **What this does not do:** the key is in memory while the app runs, and other programs of the same user may be able to decrypt it. On Android the key passes through the app's Dart code on its way between Keystore and the core.
- Private keys are never logged, exported or synced.

### 5.2 Session encryption

- TLS 1.3 within QUIC, with both sides authenticated by their Ed25519 keys.
- After the handshake, the peer's device ID must be in the paired list. Otherwise the connection closes before any application data is read. Only the pairing protocol accepts unknown devices.
- Forward secrecy comes from ephemeral key exchange. iroh 1.7.0 also enables post-quantum hybrid key exchange by default.
- **0-RTT is not used.** Its early data can be replayed and lacks full forward secrecy.
- **No second encryption layer.** TLS already runs end to end through relays. Adding Noise would cost CPU and add review work without covering another attacker.

**Connecting to pair** (sections 5.3 and 5.4) is tried twice, 3 seconds apart and for at most 20 seconds each, before an error is shown. Only connecting is repeated. Once there is a connection, a failure ends pairing, so that no user is asked twice and no code or proof gets a second try by itself.

### 5.3 Pairing by QR code or link

The displayed code contains a format version, the device ID, address hints, relay URL and a random 128-bit one-time secret. It expires after 5 minutes and works once.

1. The scanner connects and requires the device ID from the code. This authenticates the displaying device.
2. The scanner sends a keyed BLAKE3 MAC, with the one-time secret as key, over both device IDs and a value exported from the TLS session. This authenticates the scanner.
3. The scanner sends its real name with the proof, and the displaying device asks its user. Only after a yes does it send its own real name. Both then store the other's key.

The same content as a link supports remote pairing. Anyone who obtains the link within its lifetime can pair, so the UI must say to send it over a trusted channel, and the confirmation in step 3 is required.

**Scanning.** The Android app scans the code with the phone's camera; computers use the link. The camera runs only while the scanner is open. The core gets each picture as grey pixels, looks for a code (`crates/sharelink-core/src/scan.rs`) and accepts only a text that is a valid pairing link. From there on, it is the same as a typed link. Pictures stay in memory and are neither stored nor sent. Everything in front of the camera counts as hostile: sizes are checked, and a failure inside the QR library counts as "no code".

### 5.4 Pairing by 6-digit code

**Why a typed code would need a PAKE.** Six digits is about 20 bits. If the code were hashed or used directly as a key, an attacker who saw the exchange could try all million values offline. A PAKE (password-authenticated key exchange) allows only one guess per live attempt.

**Why nearby only.** Over the internet the code would also have to tell a server which device to find. The server would then learn the code itself. Avoiding that needs a longer code in two parts and a mailbox server. QR or link covers remote pairing without either.

**Decision (2026-12-20): compare a code instead of typing it.** No PAKE crate was good enough: `1Password/cpace` reports an audit but follows a 2022 draft and has no release, and `spake2` 0.4.0 says it is unaudited and probably not constant-time. Comparing codes needs no PAKE. It relies on both users really comparing, so the app must ask a clear question and never preselect "yes".

Flow, over a new iroh connection:

1. The initiator sends a commitment: a BLAKE3 hash over a random 32-byte nonce, both device IDs and a value exported from the TLS session.
2. The responder sends its own random nonce. The initiator then reveals its nonce, and the responder checks it against the commitment.
3. Both derive the 6 digits from both nonces, both IDs and the exported value, and show them.
4. Both users confirm that the codes match. Each device stores the other only after its own user and the other device have confirmed.
5. **Names:** every message carries a name. It is a random temporary one, such as `Blue Falcon 42`, until both users have confirmed. The responder's confirmation and the initiator's last one carry the real names, which are the ones to store. The message format is unchanged, but a device from before 2026-12-21 stores the temporary name of a newer initiator.

An attacker in the middle has a different session with each side, and must fix its nonces before seeing the others. The codes then match with a chance of 1 in 1,000,000 per attempt, and each attempt needs both users to agree. The time limit is 2 minutes.

### 5.5 Unpairing

Unpairing deletes the peer's key locally and ends all transfers with it, in both directions, including paused ones. There is no central revocation, so a lost device must be removed on each device that paired with it. The UI must say so.

A device that is installed again has a new key, so it is a new device with an old name. Names prove nothing, so entries are never merged or removed because of them. When a device is paired whose name another entry has that is not nearby, the app asks whether it replaces that entry, and unpairs the old one only after a yes. The menu of each entry shows the first 8 characters of its device ID, to tell equal names apart.

**The other device is told,** so that it does not keep an entry that no longer works:

- The removing device connects once and sends `Removed` (7.3). If that does not work within a few seconds, nothing more is tried. Its own entry is already gone by then.
- A device that was off finds out when it next connects, since it is refused with code 2 (not paired). A device whose list of paired devices cannot be read must not use that code.
- The other device keeps its entry, marked "removed you", until its user removes it. Nothing is deleted there. The mark goes away when they pair again, or when the other device sends a normal `Hello`.
- Only a device proves its own removal: both ways need a connection with its key. A device can claim it wrongly, but then only stops others from sending to itself.
- Older versions do not know `Removed` and end the connection. They show "not paired" when they next send.

## 6. Discovery, connection and path selection

### 6.1 Discovery

| Method | Used for | Notes |
|---|---|---|
| Last known addresses | First attempt | Free and fast |
| mDNS | Same network | Often blocked on guest and company Wi-Fi |
| BLE advertisement | Nearby, different or no network | Carries a short tag, not data |
| Relay | Internet | Reached by device ID and relay URL |

**Privacy.** Advertising a fixed device ID lets anyone on a network track a device. Records therefore carry rotating tags, which only paired devices recognise.

- **Discovery key:** both devices derive it at pairing, with BLAKE3 from both device IDs and the value exported from the TLS session. It is never sent. Each pair has its own key, and pairing again gives a new one. Devices paired before 2026-12-21 have none: they connect by address, but are found automatically only after pairing again.
- **Tag:** the first 16 bytes of a BLAKE3 keyed hash over `sharelink discovery tag v1`, the ID of the announcing device and the number of the current 15-minute window (Unix time in seconds divided by 900, 8 bytes, little-endian). The receiver also accepts the window before and after, as clocks differ.
- **Record:** DNS-SD service `_sharelink._udp.local.`, with the IPv4 port. The instance and host names are random, and change with the tags. Text entries: `v` is 1, `p6` is the IPv6 port, and `t0` to `t15` hold up to 7 tags each, in hex and sorted. Random tags fill the last entry, which hides how many devices are paired. At most 112 paired devices are announced.
- **While a pairing screen is open,** the record also has `id`, the device ID, and `n`, a random temporary name (section 5.4). It is chosen when the screen opens, and shown there too. A device that is not paired with anyone, and is not pairing, announces nothing.
- **Repeating:** others forget a record after 2 minutes, and an answer can get lost on Wi-Fi. So a device announces its record again every 45 seconds, and asks for others at least about once a minute. It does both at once when the app becomes visible again, since Android lets a hidden app hear nothing. The repeated record is the same until the window ends, so it tells no more than the first one.
- **Shown to the user:** a paired device is "nearby" while one of its records is known. One that leaves without notice stays listed for up to 2 minutes. This is only a hint: sending to a device that is not seen is allowed. A sender that waits to reconnect tries at once when the device appears.
- **Looking again:** the user can ask for this with a button, or by pulling the list down on Android. The device then announces itself and asks at once. It also asks each known device, and forgets those that do not answer within 10 seconds.
- **Diagnostics:** Settings has a view for finding out why a device is not seen. It shows the network interfaces in use with their addresses, how many records of other devices are known, when the last new or changed one was heard, and when this device last announced itself. The mDNS library does not report a record that is merely repeated, so the view cannot show when that was. For each paired device it says whether this device hears it, and if not, whether others are heard. A device cannot know whether another one hears it, since nothing in a record says so, so the view has to be opened on both to find the side that does not hear. For each transfer since the app started, it shows the connection type on this device, the data rate, the current and the shortest delay, the loss if this device sends, and what holds the transfer up: this device, the other one or the network (`limit.rs`). That comes from what the transfer waited for during the last second: its own storage and hashing, free streams from the other device, or the network. A receiver cannot tell a slow network from a slow sender, and says so. Nothing is claimed if no wait took more than half of the time. It has no keys, codes or paths, and is neither logged nor sent.
- **Last seen:** the app keeps when each paired device was last nearby, in the file `seen` (one line per device: ID, tab, seconds since 1970), with the same protection as the history. It stays on this device, holds one time per device, and is removed with the pairing at the next change.
- **Link-local IPv6 addresses** (`fe80::/10`) in a record are ignored by the receiver. iroh 1.7.0 drops the interface they belong to, so connections over them fail, and can make a connection fail that has other addresses too. Devices need IPv4 or another IPv6 address to find each other. The record itself is unchanged.
- **By address:** for networks where paired devices do not find each other, Settings has the option "Connect by address". It is off by default, and nothing else depends on it.
  - While it is on, the device listens on UDP port 29417 instead of a random one, from the next start on, so that a firewall can allow it. If another program has that port, a random one is used and Settings says so. Settings shows the device's addresses with the port, for copying.
  - The user types the address of a paired device into its details. Only IP addresses in private networks are accepted (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `fc00::/7`, and this computer itself): no names, since looking them up asks a server, and no public addresses. The port is 29417 if none is given.
  - A connection to the address is the same as any other, with the same encryption and key check. The option lets nobody in: devices that are not paired are refused like before, and pairing by address is not possible. The addresses are used only while the option is on, and only while the device is not found in the normal way.
  - A router can give the address to another device later. If that one runs Sharelink too, it answers on the same port. The key check refuses it, but iroh 1.7.0 then fails the whole attempt, and remembers the address for later ones: about half of them failed in a test. So each attempt first checks who answers at the address, with a connection of its own that has a key and a port for one use. Only if the right device proves its key there is the address used. The other device sees a stranger and refuses it.
  - **Phone hotspots** often hide devices from each other. There, the phone is the network's gateway. So while the option is on, a computer that does not find a paired device also asks the gateway of each of its networks at port 29417, three at most and only private IPv4 addresses, with the same check. The phone needs the option too, since it listens on that port only then. This finds the phone from the computer. In the other direction, an address may still have to be typed in. Whoever runs a network can read the ID of the device that is looked for in that attempt, which is why this belongs to the option.
  - "Save and try" does the same check. The other user does not see this.
  - The addresses are in the file `addresses` (one line per device: ID, tab, address), with the same protection as the history. They are removed with the pairing, are never logged, and never leave this device. The setting is the line `lan_access` in `settings`; older versions ignore both.
- **Records are not trusted.** A copied or invented record leads at most to a connection that fails the key check.

**What still allows tracking:**

- iroh puts the ID of the device being connected to in the first packet of a connection, where it can be read. Someone who can capture that traffic learns the ID when a transfer starts. On most home Wi-Fi, other devices cannot see it, but the network's operator can. iroh 1.7.0 has no setting for this.
- The IP address and port stay the same across windows, while the network and the app do not change. With "Connect by address", the port is always the same, which also shows that Sharelink runs there.
- While a pairing screen is open, the record shows the fixed device ID.

### 6.2 Internet rendezvous

The proposal included a rendezvous server. v1 does not need one:

- Each device stays connected to one home relay, and paired devices store each other's relay URL.
- To connect, a device contacts the peer's relay with the peer's ID. The relay forwards the first packets, and iroh then attempts a direct connection.
- If a peer has moved, the device tries the other relays in the configured list.

When the relay list grows too long for that, we add a self-hosted `iroh-dns-server` for lookups.

**Reachability.** A device must be running and connected to its relay. Android will not keep a background app connected for free. See section 9.4.

### 6.3 Candidate paths

All available IP paths are tried at once and share one encrypted connection.

| Class | Path | v1 |
|---|---|---|
| 1 | Same network: Ethernet or Wi-Fi | Yes |
| 2 | Wi-Fi Direct or Android hotspot | Phase 6. Appears as a new local network |
| 3 | Direct internet, IPv6 or punched IPv4 | Yes |
| 4 | Relay | Yes |
| 5 | Bluetooth | Phase 6, small items only |

### 6.4 Selection policy

- Choose the best class, then the lowest latency within it. Move when a better path is validated, without restarting the transfer.
- **Do not run speed tests.** They use the bandwidth and battery the transfer needs, and Wi-Fi speed changes too quickly for a result to last. Observed throughput is recorded and used only to leave a path that has stalled.
- Class 2 is started only when no class 1 path exists, since it can interrupt the device's normal Wi-Fi.
- iroh does the path handling. Its custom selector is an unstable feature, so v1 uses the built-in policy and observes it through the stable path events. **[verify, Phase 4]** that the built-in policy prefers direct paths over relay and moves during a transfer.

**Shown to the user.** Once a second, a running transfer reports the path in use: the other device's address, the round trip, and what this device uses for it. A change of path changes only the label.

- Wi-Fi and cable are read from this device's own network interfaces (`netdev`). Cable is only said for physical hardware, since virtual adapters look the same. Anything else, or more than one possibility, is shown as "local network". The other device may use something else, which is not known here.
- Loss is shown only to the sender, since a receiver cannot know what did not arrive.
- "Connected" is shown only during a transfer. Nothing is sent to find any of this out.
- The Wi-Fi band is not shown, since desktop systems do not report it reliably. Addresses are only for the screen and are not logged.

### 6.5 Networks that block UDP

The connection to the relay runs over HTTPS, so transfers still work, more slowly.

## 7. Transfer protocol

### 7.1 Connections and versions

- Protocol identifiers (ALPN): `sharelink/1` for transfers, `sharelink-pair/1` for pairing.
- The number changes only on incompatible changes. Everything else uses feature negotiation.
- The first message each way is `Hello`: protocol minor version, feature names, limits, app version, and since 2026-12-24 the device's name (field 4) and platform (field 5). The session uses only features both sides list. Unknown names are ignored.
- **Name and platform** are optional. Older versions do not send them and skip them when they arrive, so old and new versions work together. A missing or unusable value leaves what was known before.
  - They are only for the screen and nothing depends on them, since a device can claim anything. A paired device can take the name of another one, but it keeps its own entry and cannot use the other's.
  - Name: control characters and invisible characters, including those that change the direction of text, are removed. Then it is cut to 64 characters. If nothing is left, it counts as missing. The app cleans its own name in the same way.
  - Platform: exactly `linux`, `windows`, `macos` or `android`. Anything else counts as missing, and the app shows a neutral icon.
  - App version: at most 32 letters, digits, `.`, `-` and `+`. Anything else counts as missing.
  - A device learns them with the first transfer in either direction, not while pairing. A new name is therefore seen after the next transfer. The command-line tool sends no name, so that one given at pairing stays.
  - The name is kept in the list of paired devices. Platform and version are in the file `about` in the data folder (one line per device: ID, platform, version, and `removed` if it has removed this one, separated by tabs), with the same protection as the history.

### 7.2 Streams

- One bidirectional control stream carries length-prefixed Protocol Buffers messages, at most 1 MiB each. Protocol Buffers are chosen because old versions skip unknown fields.
- Each chunk uses its own one-way stream, so a lost packet delays one chunk and not the others.
- Streams in one QUIC connection share one congestion controller. More streams therefore do not add bandwidth. They keep the disk, hashing and network busy together. The sender keeps 8 chunks in flight.
- **Lost packets:** iroh's default (Cubic) takes every loss as a sign of an overloaded network and slows down by about a third. Wi-Fi also loses single packets when it is not overloaded. The sender therefore uses its own rule (`pace.rs`): a loss counts only if the round trip is at least 5 ms longer than the shortest one seen, or if more than 2% of about the last 1 MiB is lost. When it counts, the reaction is the usual one. This concerns only the sender, so the messages are unchanged and devices with older versions work with it.
  - On a simulated link of 60 MB/s with a 6 ms round trip and 0.1% loss, this gave 58 MB/s instead of 9 (`scripts/stages.sh`). The app logs the round trip and the loss after each transfer it sent.
  - **Pauses of the radio:** a phone that saves power receives nothing for 100 ms and more at a time, which makes the round trip long without any queue. Up to 0.1.4, a longer round trip ended the fast start at once, and the sender then grew by one packet per round trip. Now the fast start ends only when three round trips in a row did not get at least a quarter more through, and later growth is one packet per 10 ms. During a delay with a round trip under 25 ms, the fast start waits, since that is more likely a queue or a busy receiver. On a simulated link of 10 MB/s that delivers only during 5 of every 100 ms, this gives about 9 MB/s instead of 1.5, without any loss (`scripts/stages.sh pauses`). **[HW]** Not confirmed on a real phone yet.
  - With such pauses and 0.1% loss together, it reaches 1.9 MB/s on the same link, and iroh's default 0.9. Wi-Fi repeats lost packets itself, so this is rare.
  - On a link with a usual queue (30 ms), it leaves other traffic at least as much as it takes. On one with a very short queue (2 ms), it takes most of the link while a transfer runs, since losses there come without a delay.

### 7.3 Control messages

| Message | Direction | Content |
|---|---|---|
| `Hello` | Both | Versions, features, limits, name and platform (7.1) |
| `Offer` | Sender | Transfer ID, total size, file count |
| `ManifestPart` | Sender | File entries, split over several messages |
| `Accept` / `Reject` | Receiver | Decision and reason |
| `Want` | Receiver | Chunk ranges needed per file. The same message starts and resumes |
| `FileEnd` | Sender | Final BLAKE3 hash of the file |
| `FileDone` | Receiver | File verified, or failed. For the last file: all files are in place (7.6) |
| `Kept` | Receiver | File index and how many of its bytes are stored. Only for a sender with the feature `kept` |
| `Paused` | Receiver | The same content as `Kept`, tag 13: the receiver has paused. Only for a sender with the feature `paused` |
| `Cancel` | Both | Reason |
| `Removed` | Both | Empty. The first and only message, in place of `Hello` (5.5) |
| `Continue` | Receiver | Transfer ID, 16 bytes. The first and only message on a connection that the receiver opens, in place of `Hello`. Only for a sender with the feature `continue` |

A connection that ends early is closed with a code: 1 failed, 2 not paired, 3 replaced by a newer connection for the same transfer, 4 cancelled by the user, 5 paused by the user. After code 4 or 5 the other side stops and does not reconnect. With code 1, the closing reason is a short text for the user, such as that the receiver's disk is full. It never contains local paths. Any other code means a lost connection, so the sender tries again.

**Pause.** Either side pauses by closing with code 5. Both keep what they have, as after a lost connection. To continue, the sender sends the same transfer again, which resumes (7.6), and the receiver accepts it without asking the user again. The receiver can ask it to. An older version reads code 5 as a lost connection: an older sender therefore reconnects at once, and an older receiver waits.

**Confirmed pause.** Closing sends a single packet. If that is lost, the sender sees a lost connection, shows "Waiting" and starts again. So a receiver that pauses first stores what it has, then sends `Paused` with the final number, which is repeated until it arrives. The sender confirms by closing with code 5. If that does not come within 2 seconds, the receiver closes with code 5 itself, as before.

- **Older versions:** the feature `paused` in the sender's `Hello` says that it understands this. Up to 0.2.0 it is missing, and the receiver then only closes, with the number in the reason. An older receiver does the same, which a newer sender still understands.
- A number for a file that does not exist is ignored, and the pause counts all the same.
- A pause by the sender still is a single packet. If it is lost, the receiver shows "Interrupted" instead of "Paused", and nothing starts again by itself.

**Continue.** A receiver whose transfer is paused or interrupted can ask the sender to go on. It opens a connection, sends `Continue` with the transfer ID, and the sender answers by closing with a code: 6 it continues, over a connection that it opens itself, 7 its own user paused it, 8 it no longer has it (cancelled, ended, or the files changed). If there is no answer, or nothing comes after a yes, the receiver asks again after 1 to 10 seconds, and at once when it finds the sender on the network, until it works or the user cancels.

- **What it can do:** only start again what this sender was already sending to exactly this device, and what its user did not pause. The device is known by its key, as for every connection. Unpaired devices are refused with code 2 before anything is read. A wrong ID and the ID of a transfer to another device both get code 8, so that the answer tells nothing. No file, path or destination can be named.
- **After a restart** the sender lists its unfinished transfers as paused by the restart (7.9), so the receiver can continue them, also those that its user had paused before. Until it has looked at the files again, it gives no answer.
- **Older versions:** the feature `continue` in the sender's `Hello` says that it understands this. Up to 0.1.5 it is missing, so nothing is sent and the app shows no button.
- The receiver's list of transfers is in memory only. If its app was closed, only the sender can continue. The stored data is kept (7.6).

**Stored bytes.** Both sides show what the receiver has stored. While a file arrives, the receiver sends `Kept` 4 times a second if the number has changed. A receiver that pauses first stops and stores what it has, then sends the final number in `Paused`. If it has to close by itself, with code 5, an encoded `Kept` is the reason. A sender that pauses stops handing over chunks and waits up to 2 seconds until everything on the way is confirmed, then closes. If that takes longer, as on a slow link, or after a lost connection, it shows the last number it was told, which can be lower until they connect again.

- **Older versions:** up to 0.1.5, any unknown message ends the transfer. `Kept` is therefore sent only if the sender's `Hello` lists the feature `kept`. A receiver that does not list it sends none, and the sender then counts what it hands to the network, as before. That can be about 110 MB more than what is stored: 100 chunks that the receiver's network accepts unread, and 10 MB on the way. A reason that is not a `Kept`, such as the text of older versions, is ignored.
- The numbers are only for the screen. A number for a file that does not exist breaks the protocol, and one above the size of the file counts as its size.

A file entry holds: index, relative path, size, modified time, executable flag and chunk size. Links, devices and other special files are skipped and reported.

### 7.4 Chunks

- **Size:** 1 MiB for files up to 64 GiB, 2 MiB up to 128 GiB, 4 MiB above. Small chunks lose less work on slow links. The sender sets the size per file, and the receiver accepts only powers of two from 1 to 4 MiB.
- **Small files:** a file under 1 MiB is a single chunk. Packing many small files into one stream is a negotiated feature, added if Phase 1 measurements justify it.

Chunk stream header, 64 bytes, integers little-endian:

| Offset | Size | Field |
|---|---|---|
| 0 | 16 | Transfer ID, random |
| 16 | 4 | File index |
| 20 | 8 | Chunk index |
| 28 | 4 | Data length |
| 32 | 32 | BLAKE3 hash of the chunk |

### 7.5 Hashing

- BLAKE3 is a tree hash. The chunk hash is the subtree value at the chunk's position, and chunk hashes combine into the standard BLAKE3 hash of the file. Sending can therefore start before the whole file has been read. **[verify, Phase 1]** using the `blake3` crate's low-level API. If it is unsuitable, use plain chunk hashes plus a hash over their list.
- **What this protects against:** TLS already detects tampering in transit. Chunk hashes catch disk errors, a source file changing mid-transfer and our own bugs. They also make resume safe, and will let a group member check chunks that came from a third device.

### 7.6 Receiving and resume

Data is written to `.sharelink-<id>.part` in the destination folder, beside `.sharelink-<id>.journal`. The ID is derived from the peer, transfer and file index, so peers cannot disturb each other's files and long names still fit.

- **Transfer ID:** derived with BLAKE3 from both device IDs and the manifest (paths, sizes, modified times). Sending the same unchanged files again therefore resumes by itself, and the sender needs no saved state.
- **Journal:** a header with format version, peer ID, transfer ID, file index, modified time, size, chunk size and path, then one 44-byte record per chunk: chunk index (8), chunk hash (32), checksum (4, the start of the record's BLAKE3 hash). It is append-only. Everything from the first damaged or incomplete record on is dropped.
- **Clean stop marker:** after flushing the data, a record with the highest possible index is added. The journal is trusted only if this is its last record.
- **Locking:** the journal is locked while in use, so the same file cannot be received twice at once. If the same device starts the same transfer again, the new connection replaces the old one, which may be dead without the receiver knowing yet.
- **Order of work:** verify the chunk, write it, then append the record.
- **After a clean stop,** data and journal have been flushed, so the journal is trusted.
- **After a crash,** the journal may be ahead of the data on disk. Recorded chunks are hashed again from the part file, and any mismatch is requested again. Chunks known to be missing are requested meanwhile. This avoids flushing the disk after every chunk.
- **Completion:** check the final hash, flush, then rename into place without overwriting. Name conflicts get a numbered suffix.
- **Small files:** flushing takes most of the time of a small file. For files up to 1 MiB, the receiver therefore answers `FileDone` once the hash is right, and flushes and renames up to 32 files in the background. A file is still renamed only after its own flush, so a crash never leaves a damaged file under its final name. `FileDone` for the last file is sent only once every file is in place. If saving a file fails, the next `FileDone` carries the error and the transfer ends. A sender must therefore not treat a file as delivered until the whole transfer is. The messages themselves are unchanged, so older versions work with this.
- **Telling the user:** the receiver reports a transfer as finished as soon as every file is in place. It then keeps the connection open until the sender closes it, so that the last `FileDone` is not lost. On Android the app says "Saving" while it moves the files to Downloads, and "received" after that.
- **Replaced connection:** a new attempt waits up to 10 seconds for the old one to finish saving, and only then looks up which files are in place. Otherwise a file could be received twice.
- **Finished files:** a transfer keeps `.sharelink-<id>.done` in the receive folder until all its files are complete. A single file has one too: the connection can end after the file is in place but before the sender hears of it, and without the record it would be received twice. The ID is derived from the peer and transfer. It has one line per saved file: checksum (the first 16 hex digits of the BLAKE3 hash of the rest), file index and path inside the folder, separated by tabs. When the transfer resumes, the receiver answers `FileDone` for these files without a `Want`. Damaged lines are ignored, and a file that is gone or has another size is received again.
- **Changed source:** a different size or modified time gives a new transfer ID, so the file starts again. If the final hash does not match, the partial data is deleted, since it may mix two versions.
- **Interrupted, not cancelled:** a lost connection and a closed app are shown as "interrupted", on both devices. "Cancelled" means that someone cancelled. On a computer, closing the window first closes all connections, for at most 2 seconds, so that the other device sees it at once and not after a timeout.
- **Kept bytes:** when a transfer starts again, both devices show at once what the receiver has kept. After a restart of the app, the sender shows no number until then.
- **Final hash on resume:** the sender reads the chunks the receiver already has and hashes them again. This costs disk reading but no network traffic.
- **Old transfers:** part files, journals and records of finished files are removed once they have not changed for 7 days, and the user is told how many files and bytes were removed. A journal that is in use, and a record whose transfer still has a recent journal, are kept. The receiver checks when it starts and once a day. Only our own names are touched, and links are not followed.

### 7.7 Receiver safety rules

The receiver treats every field as hostile, even from a paired device.

- Reject absolute paths, `..`, drive letters, NUL and paths that leave the receive folder through a link.
- Rename names that are invalid on the platform, such as `CON` or trailing dots on Windows, and names that start with `.sharelink-`, which are ours. Detect names that collide by case or Unicode form.
- Check free disk space before accepting. Enforce declared sizes, file counts and message sizes. Data stored by an earlier attempt counts as space already used. A disk that fills up later ends the transfer with a clear message, and sending again resumes it.
- Limits per transfer: 200,000 files, 64 MiB for all paths together, and 4,194,304 chunks per file (16 TiB with 4 MiB chunks). They bound the memory a peer can make the receiver use.

### 7.8 History

The app keeps a list of the last 5,000 transfers that ended, whether they completed or not. It stays on the device, is never sent, and the user can clear it.

- **File:** `history` in the data folder, readable only by this user on Linux, macOS and Android. It is replaced in one step, like the device list.
- **Format:** UTF-8 text, one line per transfer, oldest first, with eight fields separated by tabs: end time (seconds since 1970), `in` or `out`, total bytes, name of the other device, label (the file name, or the number of files), error, ID of the other device, and the full path of the first received file. An empty error means that the transfer completed. The path is empty if files were sent, or if it has control characters, is not UTF-8 or is longer than 4,096 bytes. Lines from before 2026-12-24 have only the first six fields, and stay readable. Older versions of the app leave out lines with eight.
- **Safety:** peers choose names, so control characters become spaces and each text is cut to 300 characters. Damaged lines are left out.
- **Show in folder:** the file manager shows the received file, but never opens it, since another device sent it. The path must be a full path to something that exists. Programs are started directly, never through a shell: `explorer.exe /select` on Windows, `open -R` on macOS, and on Linux `dbus-send` to `org.freedesktop.FileManager1`, or `xdg-open` with the folder if that fails. On Android, an intent shows Downloads/Sharelink, or the list of downloads if the phone cannot show that folder. **[HW]** Untested on real devices.
- An offer the receiver declined is only in the sender's history. A transfer that is waiting or paused when the app closes is in neither, since it has not ended.
- The command-line tool does not write a history.

### 7.9 Continuing after the app was closed

The app remembers what it is sending, so that the user does not have to choose the files again.

- **File:** `unsent` in the data folder, with the same protection as the history.
- **Format:** UTF-8 text, one line per transfer: the ID of the receiving device, then the absolute paths of the chosen files and folders, separated by tabs. A transfer with a path that has control characters or is not UTF-8 is not remembered. Damaged lines are left out.
- At the next start, these transfers are listed as paused. The user continues them, and they resume as in section 7.6. If the files or the pairing are gone, the entry is dropped.
- A transfer leaves the file when it completes, fails or is cancelled. If the other device cannot be reached for 5 minutes, it is paused instead of failing.
- On Android the paths are the app's own copies. They are deleted once no transfer needs them.

## 8. Relay and scaling

- We run the unmodified `iroh-relay` server. It stores no user data, and relays only ciphertext.
- **"Stateless" has a limit.** A relay holds live connections in memory, and both peers must be connected to the same relay. Two instances behind one load-balanced hostname could split a pair. **[verify, Phase 4]** We therefore scale by adding relays with separate URLs, and each device picks a home relay by latency.
- Losing a relay drops only its live connections. Devices move to another relay, and transfers resume.
- **Access control is required.** The server's default accepts everyone. It supports an allowlist, a shared token, or an HTTP check per connection. A shared token inside a public app can be extracted, so it suits private use only. See open question 2.
- Relay traffic costs money per byte, so limits per device are needed before a public release.

**Group transfers later.** Per-chunk hashes do not depend on which peer sends a chunk, so a receiver could ask several peers for different ranges. The transfer ID does depend on the pair of devices, so groups would need their own ID, added as a negotiated feature. v1 adds nothing else for this.

## 9. Platform notes

### 9.1 Linux

- BLE goes through BlueZ. Wi-Fi Direct support varies by driver and network manager, and is not planned.
- The device key is a file that only its owner can open, not an entry in a keyring (section 5.1).
- Firewalls such as `ufw` and `firewalld` may block mDNS and incoming UDP.

### 9.2 Windows

- Windows Firewall prompts on first use. The installer should add a rule.
- Unsigned installers trigger SmartScreen warnings. Signing needs a certificate.

### 9.3 macOS

- Local network access needs the user's permission, and mDNS counts as local network. Developer forum posts report the prompt does not always appear on macOS 15 and 26. Command-line tools can behave differently from apps.
- Distribution outside the App Store needs an Apple Developer account, signing and notarization.
- The app does not use the App Sandbox, which would limit the folders it can receive files in. Only the App Store requires it.
- We plan no Wi-Fi Direct on macOS, as we know of no public API for it. **[verify, Phase 6]**

### 9.4 Android

- **Local network permission.** Apps targeting API 37 (Android 17) must hold `ACCESS_LOCAL_NETWORK`. It covers TCP, UDP and multicast, including native code. Refused UDP appears as `EPERM`.
- **Wi-Fi Direct and hotspot** need `NEARBY_WIFI_DEVICES` from API 33. Expect a confirmation on the other device. **[verify, Phase 6]**
- **Background work.** A `dataSync` foreground service is limited to 6 hours per 24 hours for apps targeting Android 15. The `connectedDevice` type fits device-to-device transfer better, but its use here must satisfy Google Play policy. **[verify, Phase 5]**
- **During a transfer,** the app runs a `connectedDevice` foreground service with a notification, and holds wake, Wi-Fi and multicast locks. Up to Android 13, the Wi-Fi lock keeps the radio awake with the screen off too. From Android 14 on, the system turns it into a low latency lock, which works only while the screen is on and the app in front, so the radio may sleep between packets. The sender must cope with that (section 7.2). It stops when no transfer is running, when the app is closed, or after 6 minutes of waiting for a lost connection (the sender gives up after 5). It is not started for an idle app, so a phone still receives only while the app is open. Its notification shows the progress, with buttons to pause and cancel. Progress alone changes it at most every 5 seconds, since Android makes the buttons anew with each change, and a tap at that moment can get lost. A new state, such as waiting or saving, is shown at once. Further transfers get their own. **[HW]** Untested on real phones.
- **Offers** of files get a notification with the sender, the number of files, and buttons to accept and decline. While the app is in front, it makes no sound, since the app asks too. Accepting needs an unlocked phone from Android 12 on. Questions about pairing are never in a notification, and a button never answers one. The buttons carry a random value made at each start of the app, since the numbers of questions begin again at 1 then: a button from an earlier run does nothing. They work only while the app runs.
- **The notification permission** (`POST_NOTIFICATIONS`, from Android 13 on) is asked for once, at the first offer or transfer, after the app has explained it. An offer is answered first. Refusing hides the notifications, and changes nothing else.
- **One core.** Android can close the app's screen and open a new one in the same process. The start of the new one stops the core of the old one, so that other devices do not reach a core without a screen. A transfer that ran is paused, and can be continued.
- **"Automatic" has a limit.** An idle phone cannot receive unless the app is open, a foreground service with a visible notification is running, or a push service wakes it. v1 plans the first two.
- **16 KB pages.** Native libraries must support 16 KB memory pages. NDK r28 does this by default. Google Play stops releasing updates without it from 2027-02-01.
- Shared storage goes through system pickers, not paths. For now the app copies chosen files and folders into its own cache before sending, and moves received files to Downloads/Sharelink when they are complete. Both need free space for a second copy. File descriptors in the core would avoid that. If any part of a folder cannot be read, nothing is sent and the app says why. Android does not let apps choose some folders, such as Downloads itself. **[HW]** Sending folders is untested on real phones.
- **Share sheet.** Other apps can share files with Sharelink. The user then chooses the devices, so nothing is sent without a choice. Only `content:` addresses are accepted: a `file:` address could name the app's own private files, such as the device key. Text without a file is refused. **[HW]** Untested on real phones.
- **Camera.** For scanning pairing codes (section 5.3), through Android's own Camera2. The permission is asked for only after a tap on "Scan QR". Without it, or without a camera, pairing works by link or nearby. The camera is turned off when the scanner closes or the app leaves the screen. **[HW]** Untested on real phones.
- **Updates.** The permission to install apps (`REQUEST_INSTALL_PACKAGES`) is used only for the app's own updates (section 9.6), and is asked for only after a tap on "Update". **[HW]** Untested on real phones.
- **Device key.** Encrypted with a Keystore key (section 5.1). That key works while the screen is locked, because transfers must. Some phones are reported to lose Keystore keys after updates; the app then asks to pair again. **[HW]** Untested on real phones.
- The app holds a multicast lock while it is visible, since Android otherwise drops mDNS packets.

### 9.5 Bluetooth

- iroh's own BLE documentation quotes about 100 kbit/s per connection. At that rate 1 MB takes about 80 seconds, and 1 GB about 22 hours.
- BLE data transfer is therefore limited to small items (proposed limit: 1 MB) with a visible warning. For anything larger, the app uses BLE to exchange hotspot details and moves to Wi-Fi.
- We found no permissively licensed Rust crate that clearly covers advertising on all four platforms. btleplug only scans and connects. Expect separate platform code.
- BLE needs an application-level encrypted session, as iroh's custom transport interface is unstable. The design is decided in Phase 6.

### 9.6 Updates

**The check**

- **What it does:** it asks GitHub for the newest release and compares plain `MAJOR.MINOR.PATCH` numbers. Drafts, pre-releases, other tags and unclear answers are never offered. The check never downloads or installs anything.
- **When:** when the app starts, at most once in 24 hours, also counting checks that failed. The user can turn this off, and is told about it at the first start. Before the user has answered that notice, and while it is off, nothing is asked. "Check for updates" in Settings always asks. There is no check in the background.
- **Request:** one `GET` over HTTPS to `api.github.com/repos/infrahomeserver-max/sharelink/releases/latest`, with the name `Sharelink` and nothing about the device, its version or its user. GitHub sees the IP address and the time. Redirects are not followed, so no other host is contacted. The answer may have 1 MiB and take 20 seconds.
- **Encryption:** rustls with the same algorithms as transfers, and the root certificates of `webpki-roots`, which come with the app.
- **File `updates`** in the data folder, one setting per line, with a tab after its name: `automatic` and `told` (`yes` or `no`), `checked` (when the last check began, in seconds since 1970) and `found` (the newest release known). A missing file means on, but not told yet. In a damaged file, whatever is unclear counts as off. Older versions ignore the file.
- **Shown to the user:** one line on the main screen, which a small icon hides until the next start, and a dot at Settings. Both go once that version is installed. A failed check is shown only after "Check for updates".

**Installing it**, only after the user taps "Update"

- **One line for all of it:** the line that offered the version then shows the progress, "Restart" on computers, or a short reason with "Try again". Settings shows the same. All other notices of the app have the same slim form.
- **Where:** in a release, on Android and on computers where the app is in a folder of its own that this user may change. Test builds (`-dev`) and all others have only "Download", which opens the page of the release, and on computers "Copy install command", with the command from the README. The app never runs that command and never asks for administrator rights.
- **During transfers** it waits, and says so. A paused transfer does not hold it up: it can be continued after the restart.
- **Download:** first `SHA256SUMS` of exactly that version (64 KiB at most), then the one file for this system (300 MB at most), both from `github.com/infrahomeserver-max/sharelink/releases/download/`. GitHub redirects each request once to `release-assets.githubusercontent.com`, with an address that expires. A redirect to any other host, or a second one, ends the download. The requests have the name `Sharelink` and nothing about the device. GitHub sees the IP address, the time, and the system by the file's name.
- **Space:** before the download, there must be room for what is missing and three times the file.
- **After a break** it goes on where it stopped, also after a restart of the app. The unfinished file in `update` in the data folder has its expected checksum as its name, so parts of different files never mix. After 10 attempts in a row that bring nothing, it gives up and keeps what arrived.
- **Checksum:** SHA-256, compared before anything else reads the file. If it is wrong, the file is deleted. This protects against damaged downloads, and not against someone who controls the releases on GitHub: they could change both files. On Android, the signing key protects against that. On computers, only signed apps would (section 9.1 to 9.3).
- **Android:** if Sharelink may not install apps yet (`REQUEST_INSTALL_PACKAGES`), the tap on "Update" opens Android's page for that, and nothing is downloaded before. The update goes on when the user comes back. Android can close the app while that page is open, so the version and the time are written down before. At the next start, the update goes on by itself if it is allowed now, this was less than an hour ago and the version is still the newest. That note is used once. It never skips Android's own question. The app compares the file's package name, version and signing key with its own, to give a clear reason, and hands it to Android's `PackageInstaller`. Android checks the key again, always asks the user, and closes the app.
- **Computers:** once the download is checked, the app waits for a tap on "Restart". Then:
  1. The new version is unpacked into the folder `.sharelink-update` next to the app, with the system's own `tar` or, on macOS, `ditto`. It must hold the app and nothing else, and its program is started once with `--sharelink-version`, to prove that it runs here and is the promised version.
  2. The new program is started with `--sharelink-finish-update` as a helper, and the app closes. On Windows the helper runs from a copy, since a folder with a running program cannot be renamed. If the app is still open after a minute, the helper changes nothing and ends.
  3. The helper renames the old folder away and the new one into its place, and starts it. The new version reports once it has read the paired devices. The old one is deleted only then.
  4. If the new version ends, or does not report within 90 seconds, the helper puts the old one back, starts it, and the app tells the user why.
- If the computer loses power between the two renames, the app's folder is missing. The install command repairs that, and no data is lost.
- **For tests,** a build can get its updates from a server on the same computer, if the file `test-server` was there when it was built. Such a build starts the update without a tap on computers. `build-version.sh check`, which every build for a release has to pass, refuses it. A release has no setting for another server.

### 9.7 Theme

The app is dark at first, also on a light system. Settings has System, Light and Dark. The choice is the line `theme` in the file `settings`, with `light`, `dark` or `system`. If the line is missing, it counts as `dark`, and another word counts as `system`. Versions up to 0.2.0 wrote `system` also when nobody had chosen it, so after an update from them it stays. The start screen, before the settings are read, is always dark. Versions before 0.1.6 ignore the line `theme`, and drop it when they save.

On Android, the icons in the status bar and the navigation bar follow the theme of the app, not that of the phone: light ones in dark, dark ones in light. Each page says so to Flutter, and the app's theme is also told to the activity, which asks Android for it again whenever the app comes to the front, gets the focus or the phone changes its own theme.

The look is the same on every system and flat: solid surfaces, near black or near white, with borders of 1 px. There are no gradients, glow or blur, and only dialogs have a shadow. One accent, the green of the icon, is used only for the main button, progress, a count next to a tab and what is selected, and covers less than 5% of a screen. A green dot means that a device is there, and its status next to it is in the color of other text. Red means an error. Every action is a button with a border or a filled surface and corners of 12. Only icons in a header, in a field and the menu of a device have neither. All colors, sizes, weights and animation times are in `app/lib/theme.dart`. Text has a contrast of at least 4.5 (WCAG AA) and shapes that mean something at least 3. Screens change within 250 ms. With "Reduce animations", or the system's own setting, they change at once.

The logo has one picture for dark and one for light, straight on the page without a tile or border. The header, Settings and empty lists have a small one. The welcome screen has a large one with circuit lines. These and all app icons are made from the pictures in `assets/icon/` by `scripts/icons.sh`, which only scales, crops clear edges and converts them. The artwork is the only thing that is not flat. Android's launch screen is the dark page with the artwork, also on a light phone, since the start screen after it is dark too. Notifications have the artwork in one color as their icon, in the accent.

### 9.8 Layout, tabs and the view of transfers

The layout is compact. Headers are 48 high, and buttons are drawn 36 high, with at least 48 to hit on a phone. A device is one row: an icon with a dot for whether it is there, its name, a status such as "Linux · yesterday" that never wraps, "Send", and a menu. A screen reader and "Details" give the status in full. A transfer card has at most three lines: the name, then the percentage and the speed or what it waits for, and then the other device with the sizes or the reason. The percentage is the largest text on it. Its full sentence is shown when a finger stays on the last line. With large text, buttons move below, and nothing but names and the status is cut off.

The main screen shows devices and transfers side by side from a width of 840 on. In a narrower window, and so on a phone held upright, it has the tabs Devices and Transfers instead. The Transfers tab shows how many transfers are active. Before the first device is paired, there are no tabs. The history is behind an icon in the header everywhere. Settings is one page on every system, with the groups Device, Look, Network, and Updates and About. A name that was typed in is saved when its field or the page is left.

Settings has "Show transfers as", with Cards and Table. The choice is the line `transfers` in the file `settings`, with `cards` or `table`. If the line is missing, or has another word, it counts as `cards`. Versions before 0.2.2 ignore it, and drop it when they save.

The table has the columns name, device, direction, size, progress, speed and status, and the same buttons as a card. If there is no room, it leaves out direction, device, size, speed and status, in this order, and says them below the name. If that is not enough, as with very large text, it scrolls sideways.

### 9.9 Getting Sharelink on another device

"Pair a device" leads to a page for devices that do not have Sharelink. It shows a QR code for the newest Android app in GitHub's latest release, a button that copies this link, and the install command for Linux and macOS and the one for Windows, each with its own copy button. The page is fixed text: it contacts nobody. The README and every release page start with the same code, link and commands. The code is drawn by the same function as the pairing code, and the app draws the pictures for GitHub too (`scripts/readme-images.sh`). If the repository moves or the file gets another name, codes that were printed or shared stop working.

## 10. Open questions

1. **What is Sharelink's license?** AGPL would allow the existing BLE transport. MIT or Apache would not. The answer also sets the CI license check.
2. **Who runs the relays, and for whom?** Own devices only (an allowlist is enough), or the public (needs abuse limits and a budget)?
3. **Must an idle Android phone accept transfers?** If so: a permanent notification, or Google's push service and a server to call it?
4. **Is a 6-digit code needed over the internet,** or are QR and link enough? If needed, it requires a longer code and a mailbox server.
5. **Which minimum versions?** Android 10 is used now, as older versions need a permission to save in Downloads. Proposal for the others: Windows 10 22H2, macOS 13, Ubuntu 22.04.
6. **Will the Android app go on Google Play?** This decides target API level and background options.
7. **Is BLE data transfer worth building,** given its speed, or is BLE discovery plus hotspot enough? Recommendation: leave it out.

## 11. Sources

- iroh: [releases](https://github.com/n0-computer/iroh/releases), [1.0 announcement](https://www.iroh.computer/blog/v1), [release policy](https://docs.iroh.computer/about/release-policy), [relays](https://docs.iroh.computer/concepts/relays), [relay server](https://github.com/n0-computer/iroh/tree/main/iroh-relay), [discovery](https://docs.iroh.computer/concepts/discovery), [Bluetooth](https://docs.iroh.computer/transports/bluetooth), [Builder API](https://docs.rs/iroh/latest/iroh/endpoint/struct.Builder.html)
- [iroh-blobs](https://github.com/n0-computer/iroh-blobs), [noq announcement](https://www.iroh.computer/blog/noq-announcement)
- Crate versions and licenses: crates.io API, queried 2026-12-20
- Pairing: [CPace draft](https://datatracker.ietf.org/doc/draft-irtf-cfrg-cpace/), [1Password/cpace](https://github.com/1Password/cpace), [spake2](https://docs.rs/crate/spake2/latest)
- Android: [local network permission](https://developer.android.com/privacy-and-security/local-network-permission), [service types](https://developer.android.com/develop/background-work/services/fgs/service-types), [service timeouts](https://developer.android.com/develop/background-work/services/fgs/timeout), [Wi-Fi Direct](https://developer.android.com/develop/connectivity/wifi/wifi-direct), [16 KB pages](https://developer.android.com/guide/practices/page-sizes)
- macOS: [TN3179, local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) (read through search excerpts only)
