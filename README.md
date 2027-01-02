# <img src="app/linux/runner/resources/sharelink.png" alt="" width="64" align="center"> Sharelink

**Send files directly between your own devices over your local network, end-to-end encrypted.** No account, no cloud, and no server in between.

## Install

Install Sharelink on **both** devices.

**Android:** tap the button on the phone, or scan the code with its camera.

<a href="https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-android.apk"><img src="docs/images/download-android.png" alt="Download for Android" height="64" align="middle"></a>&nbsp;&nbsp;<img src="docs/images/qr-android.png" alt="QR code for the same download" width="148" align="middle">

**Linux and macOS**, in a terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.sh | sh
```

**Windows**, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.ps1 | iex
```

Or download the newest file:

<a href="https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-app-windows.zip"><img src="docs/images/download-windows.png" alt="Download for Windows" height="40"></a>&nbsp;<a href="https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-app-macos.zip"><img src="docs/images/download-macos.png" alt="Download for macOS" height="40"></a>

**Installed already?** Tap **Update** in the app.

Needs Android 10, Windows 10, macOS 12 on Apple silicon, or a Linux desktop as new as Ubuntu 24.04. Installing by hand, checksums, test builds, the command-line tool and uninstalling are in [docs/INSTALL.md](docs/INSTALL.md).

> **Status: early test version (0.x).** Automated tests pass on Linux, Windows and macOS, and the app starts on all three and in an Android emulator. Trials on real devices have only begun, and **its security has not been independently reviewed. Do not rely on it for sensitive files.**

<img src="docs/images/app-dark.png" alt="Sharelink on a computer, dark" height="360">&nbsp;<img src="docs/images/app-light.png" alt="Sharelink on a phone, light" height="360">

## Highlights

- **Pair once.** Compare a 6-digit code, or use a link. After that the devices recognise each other.
- **Files and folders of any size,** encrypted on the way and checked on arrival.
- **Continues where it stopped** after a lost connection, a crash or a restart.
- **Several devices at once,** each with its own speed and time left.
- **Asks before receiving,** and never overwrites your files. A second `photo.jpg` becomes `photo (1).jpg`.
- **Refuses strangers.** Only devices you have paired can offer you files.
- **Private by design.** Your files never leave your local network. The only server Sharelink contacts is GitHub, for new versions, and you can turn that off.

## First transfer

Both devices must be on the same Wi-Fi or network, with Sharelink open on both.

**1. Pair, once.** On both devices, choose **Pair a device**. On one, tap the other's name under **Nearby devices**. Both show a 6-digit code: if it is the same, choose **It matches** on both.

If the other device does not appear, choose **Scan QR** on an Android phone and point it at the code on the other device. Or choose **Copy link** on one device, send the link to the other privately, and paste it there. Then confirm on the first device.

**2. Send.** Choose **Send** beside the device. For a folder, open the menu next to it. On Android, you can also use **Share** in another app and choose Sharelink.

**3. Receive.** The other device asks first. Choose **Accept**. Received files are in your Downloads folder, or in **Downloads/Sharelink** on Android. On a computer, you can choose another folder in **Settings**.

If the connection is lost, Sharelink continues by itself. After a pause, or a restart of the sending device, choose **Continue**. What the other device paused, only that device can continue.

A phone receives files only while Sharelink is open. Some time after you leave the app, Android pauses it, unless a transfer is running.

## Command line

For terminals and computers without a screen. [Install it](docs/INSTALL.md#command-line-tool) on both devices, or use it with the app on the other one.

```bash
sharelink pair                                        # on the first device: shows a link
sharelink pair "<link>"                               # on the second. Then type y on the first
sharelink receive ~/Downloads                         # asks before accepting
sharelink send <file or folder> --to <device name>    # run it again to continue
```

The link works once, for 5 minutes. Share it privately: anyone who has it can ask to pair.

| Command | Purpose |
|---|---|
| `sharelink devices` | List paired devices |
| `sharelink unpair <name>` | Remove a device. The other one is told, and keeps its entry until you remove it there |
| `sharelink pair --with <id>` | Pair by comparing a 6-digit code |
| `sharelink id` | Show this device's ID |
| `sharelink receive <folder> --yes` | Accept everything from paired devices |
| `sharelink receive <folder> --once` | Stop after one complete transfer |
| `sharelink start-over` | Create a new key if the old one cannot be used. You then pair every device again |
| `sharelink --help` | Show all options |

## Troubleshooting

| Problem | What to do |
|---|---|
| The devices do not find each other | Check that both are on the same network, and turn off any VPN. Guest and company Wi-Fi often stops devices from reaching each other. **Can't see your device?** in the app lists more to check |
| Paired devices still do not find each other | Turn on **Connect by address** in Settings on both, and restart Sharelink. A computer in the hotspot of a paired phone then finds that phone by itself. Otherwise, Settings shows the device's address. On the other device, choose **Details** in the menu next to this one, type the address in, and choose **Save and try**. Sharelink then always uses UDP port 29417, which you can allow in a firewall. Do not forward it in your router |
| Linux with a firewall | Sharelink uses UDP on a port that changes, and UDP port 5353 to find devices. For `ufw` in a home network such as 192.168.1.x: `sudo ufw allow proto udp from 192.168.1.0/24` |
| Windows does not receive | In Windows Security → Firewall & network protection → Allow an app through firewall, allow Sharelink on private networks |
| macOS finds no devices | Allow Sharelink in System Settings → Privacy & Security → Local Network, then restart it |
| macOS says the app is damaged or cannot be checked | Run the `xattr` command from [Installing in detail](docs/INSTALL.md#macos) |
| `sharelink.exe` says `VCRUNTIME140.dll` is missing | The app brings this file, the command-line tool does not. Install the [Microsoft Visual C++ Redistributable](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist) (x64) |
| Linux says ``version `GLIBC_2.xx' not found`` | Your system is older than the build. [Build from source](#build-from-source) |
| Android says "App not installed", or that there is a problem with the package | The download may be incomplete: [check it](docs/INSTALL.md#if-the-apk-download-is-slow-or-stops). If it is complete, the installed app has another signing key, as the first tests had. Uninstall it, then pair again |
| An Android phone does not receive | Keep Sharelink open on the phone. It cannot receive while closed |
| The command-line tool cannot find the device | Give the address yourself. The receiving device shows a line such as `Listening on 0.0.0.0:51234`. Use that port with its IP address: `--addr 192.168.1.20:51234`. This works for `pair` and `send` |

## Your data

Your key, paired devices, settings and history stay on your device, in the folder listed under [Uninstall](docs/INSTALL.md#uninstall). Nothing is sent anywhere except the files you send to a paired device. If you agree to the check for new versions, GitHub sees your IP address and the time, at most once a day.

**Do not copy this folder to another computer.** It contains the key that proves who this device is. Pair the new computer instead.

## Security

Connections use TLS 1.3 over QUIC, through [iroh](https://github.com/n0-computer/iroh). Each device has its own key, and both sides check the other's key on every connection. Files are checked with BLAKE3. No relay or lookup server is used.

- While a device is ready to pair, others on the network can see its fixed ID, but not its real name. At other times, what it announces changes every 15 minutes.
- The device key is stored in a file. Windows and Android encrypt it. On Linux and macOS it is not encrypted, but only your user can open it. Other programs you run may be able to get it on any computer.
- If you lose a device, remove it on every device it was paired with.

The design and threat model are in the [specification](docs/SPEC.md).

## Known limits

- Both devices must be on the same local network. Sending over the internet is not possible.
- The builds for computers are not signed, and there are no installer packages yet.
- There are no builds for ARM computers with Linux or Windows, for Intel Macs, for 32-bit phones, or for iPhones.
- An Android phone copies files before sending and after receiving, so it needs free space for a second copy.
- Partly received files that get nothing new for 7 days are deleted. Sending them again starts over.

## Build from source

**Command-line tool.** Needs [Rust](https://rustup.rs) 1.91 or later and a C compiler.

```bash
git clone https://github.com/infrahomeserver-max/sharelink.git
cd sharelink
cargo build --release --locked -p sharelink-cli
./target/release/sharelink --version
```

**App.** Also needs [Flutter](https://docs.flutter.dev/get-started/install) 3.50.3, with its tools for the system you build for, and `rustup`. Flutter builds the Rust part by itself. On Ubuntu, first run `sudo apt install clang cmake ninja-build libgtk-3-dev`. The Android build needs Java 21.

```bash
cd app
flutter pub get --enforce-lockfile
flutter build linux --release     # or: windows, macos
flutter build apk --release --target-platform android-arm64
```

**Tests:** `cargo test --workspace --locked`, then `flutter test` in `app/`.

**Where things are:** `crates/` has the Rust core and the command-line tool, `app/` the Flutter app, `scripts/` the checks and measurements, and `docs/` the design. How a version is published is in [docs/RELEASING.md](docs/RELEASING.md), and what changed in each one in the [changelog](CHANGELOG.md).

## Plans

Next are trials on real devices, transfers over a phone hotspot, and signed installer packages. See the [plan](docs/PLAN.md).

## License

[Apache-2.0](LICENSE). The libraries it uses are listed in [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md).
