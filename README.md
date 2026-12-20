# Sharelink

Send files directly between your own devices over your local network, with end-to-end encryption. No account, and no server in between.

> **Early test version.** The command-line tool has been tested on Linux only. The app is a first trial, and no one has used it on a real device yet, and the security of both has not been independently reviewed. Do not rely on it for sensitive files.

## What it does

- Pairs two devices once, by link or by comparing a 6-digit code.
- Sends files and folders, encrypted and checked on arrival.
- Continues where it stopped after a lost connection or a crash.
- Never overwrites your files. A second `photo.jpg` becomes `photo (1).jpg`.
- Refuses devices you have not paired with.

## Download

There is no release yet. Test builds come from GitHub Actions:

1. Open the **Actions** tab and choose the latest successful run.
2. Download the file for your system under **Artifacts**. You need to be signed in to GitHub.
3. Unpack it and open a terminal in that folder.

| System | Needs | Before the first run |
|---|---|---|
| Linux app | 64-bit Intel/AMD, Ubuntu 24.04 or similar | `tar -xzf sharelink-app-linux.tar.gz`, then start `sharelink-app/sharelink_app` |
| Windows app | 64-bit Intel/AMD | Unpack it, then start `sharelink_app.exe`. Keep the files beside it |
| macOS app | macOS 12 or later | Unpack it, then `xattr -dr com.apple.quarantine sharelink_app.app` |
| Linux command line | 64-bit Intel/AMD, Ubuntu 24.04 or similar | `tar -xzf sharelink-linux.tar.gz` |
| macOS command line | Apple silicon | `tar -xzf sharelink-macos.tar.gz`, then `xattr -d com.apple.quarantine sharelink` |
| Android | Android 10 or later, 64-bit ARM | Unpack the download, open `sharelink-android.apk` on the phone and allow the installation |
| Windows command line | 64-bit Intel/AMD | Nothing. If Windows warns about an unknown publisher, choose "More info", then "Run anyway" |

The warnings appear because the test builds are not signed. Only skip them for a file you downloaded from this repository.

The Android test builds do not share a signing key. Remove the old version before installing a new one, then pair again.

**The app** has buttons for everything below. On Android, it saves received files in Downloads/Sharelink. Keep it open there during a transfer, as Android may pause it in the background. It cannot send folders from Android yet.

## Use

Both devices must be on the same network. On Windows, write `.\sharelink` instead of `./sharelink`.

**1. Pair, once.** On the first device:

```
./sharelink pair
```

It shows a link. On the second device:

```
./sharelink pair "<link>"
```

Then type `y` on the first device. Share the link privately: anyone who has it can ask to pair. It works once, for 5 minutes.

**2. Receive.** On the device that should get the files:

```
./sharelink receive <folder>
```

It asks before accepting. Add `--yes` to accept everything from paired devices.

**3. Send.** On the other device:

```
./sharelink send <file or folder> --to <device name>
```

If a transfer stops, run the same command again to continue it.

**Other commands**

| Command | Purpose |
|---|---|
| `./sharelink devices` | List paired devices |
| `./sharelink unpair <name>` | Remove a device. Do this on both devices |
| `./sharelink pair --with <id>` | Pair by comparing a 6-digit code |
| `./sharelink --help` | Show all options |

## If the devices do not find each other

- Check that both are on the same network. Guest and company Wi-Fi often blocks devices from reaching each other.
- Allow Sharelink through the firewall. On macOS, also allow it under Privacy & Security, Local Network.
- Give the address yourself. The receiving device shows a line such as `Listening on 0.0.0.0:51234`. Use that port with the device's IP address, for example `--addr 192.168.1.20:51234`. This works for `pair` and `send`.

## Security

Connections use TLS 1.3 over QUIC, through [iroh](https://github.com/n0-computer/iroh). Each device has its own key, and both sides check the other's key on every connection. Files are checked with BLAKE3. No relay or lookup server is used.

Known limits:

- Devices announce a fixed ID on the local network, so others on it can recognise them.
- The device key is stored in a file. On Linux and macOS only your user can read it. It is not yet in the system's credential store.
- If you lose a device, unpair it on every device it was paired with.

See the [specification](docs/SPEC.md) for the design and threat model.

## Build from source

You need [Rust](https://rustup.rs) 1.91 or later and a C compiler.

```
cargo build --release -p sharelink-cli
cargo test --workspace
```

The program is then in `target/release`.

## Plans

Next are normal installers with a one-line install command, and transfers over a phone hotspot. See the [plan](docs/PLAN.md).

## License

[Apache-2.0](LICENSE)
