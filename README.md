# <img src="app/linux/runner/resources/sharelink.png" alt="" width="64" align="center"> Sharelink

**Send files directly between your own devices over your local network, end-to-end encrypted.** No account, no cloud, and no server in between.

Sharelink runs on **Linux, Windows, macOS and Android**. There is an app for all four, and a command-line tool for the three desktop systems.

> **Status: early test version (0.x).** Automated tests pass on Linux, Windows and macOS, and the app starts on all three and in an Android emulator. Trials on real devices have only begun, with one phone and one laptop, and its security has not been independently reviewed. Do not rely on it for sensitive files.

## Highlights

- **Pair once.** Compare a 6-digit code, or use a link. After that the devices recognise each other.
- **Files and folders of any size,** encrypted on the way and checked on arrival.
- **Continues where it stopped** after a lost connection, a crash or a restart.
- **Several devices at once.** Each one gets its own transfer, with speed and time left.
- **Asks before receiving,** and never overwrites your files. A second `photo.jpg` becomes `photo (1).jpg`.
- **Refuses strangers.** Only devices you have paired can offer you files.
- **Private by design.** Your files never leave your local network. The only server Sharelink contacts is GitHub, to ask for new versions, and you can turn that off.

## Contents

- **Get it:** [Download](#download) · [Linux](#linux) · [Windows](#windows) · [macOS](#macos) · [Android](#android) · [Command-line tool](#command-line-tool) · [Update](#update) · [Uninstall](#uninstall)
- **Use it:** [First transfer](#first-transfer) · [Command line](#command-line) · [Troubleshooting](#troubleshooting)
- **About it:** [Your data](#your-data) · [Security](#security) · [Known limits](#known-limits) · [Build from source](#build-from-source) · [Plans](#plans)

## Download

Install Sharelink on **both** devices. On Linux, macOS and Windows, one command installs the newest release for your user, without administrator rights.

**Android**: open this link on the phone, then follow the [Android steps](#android):

**[Download the newest APK](https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-android.apk)** (about 27 MB, or 34 MB up to version 0.1.5). If the download is slow or stops, see [below](#if-the-apk-download-is-slow-or-stops). All versions are on the [Releases](https://github.com/infrahomeserver-max/sharelink/releases) page.

**Linux and macOS**, in a terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.sh | sh
```

**Windows**, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.ps1 | iex
```

**Command-line tool instead of the app**, on Linux and macOS:

```bash
curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.sh | sh -s -- --cli
```

- **Every version before 1.0.0 is a test version.** The commands install the newest one, also if GitHub marks it "Pre-release", and say which it is. From 1.0.0 on, they leave pre-releases out.
- **For a certain version**, such as `v0.1.1`, end the command with `| SHARELINK_VERSION=v0.1.1 sh` on Linux and macOS, or first run `$env:SHARELINK_VERSION = 'v0.1.1'` in PowerShell.
- **The scripts check the download** against the release's `SHA256SUMS`, and stop if it does not match. This finds damaged and swapped files. It cannot prove who made them, because the builds are not signed yet.
- **Windows and macOS do not show their usual warning** about unsigned programs for files that a script downloads. If you want to see it, download by hand.
- **You can read them first:** [install.sh](install.sh) and [install.ps1](install.ps1). They are new, and have not been tried on a real Mac or Windows computer yet.

### Download by hand

Pick the file for each device:

| Your system | App | Command-line tool |
|---|---|---|
| **Linux**, 64-bit Intel/AMD | `sharelink-app-linux.tar.gz` | `sharelink-linux.tar.gz` |
| **Windows**, 64-bit Intel/AMD | `sharelink-app-windows.zip` | `sharelink.exe` |
| **macOS**, Apple silicon (M1 or later) | `sharelink-app-macos.zip` | `sharelink-macos.tar.gz` |
| **Android 10 or later**, 64-bit ARM (most phones) | `sharelink-android.apk` | |

**From the Releases page.** Open [Releases](https://github.com/infrahomeserver-max/sharelink/releases), choose the newest version and download the file under *Assets*. Every version before 1.0.0 is a test version, also if GitHub does not mark it "Pre-release".

**If there is no release, or you want the newest build:**

1. Sign in to GitHub, which it requires for these files, and open the [Actions](https://github.com/infrahomeserver-max/sharelink/actions) tab. Any free account works.
2. Choose the newest run of **CI** on `main` with a green tick.
3. Under **Artifacts**, download the entry for your system, such as `sharelink-app-linux` or `sharelink-android`. Builds are kept for 30 days.
4. GitHub wraps every artifact in a zip. Unpack that once to get the file named in the table.

**Check the download (recommended).** Each release has a file `SHA256SUMS`. Put it in the same folder as your download. Builds from the Actions tab do not have one.

```bash
# Linux: must say OK
sha256sum --ignore-missing -c SHA256SUMS
```
```bash
# macOS: compare with the line for your file in SHA256SUMS
shasum -a 256 sharelink-app-macos.zip
```
```powershell
# Windows PowerShell: compare with the line for your file in SHA256SUMS
Get-FileHash .\sharelink-app-windows.zip -Algorithm SHA256
```

**About the warnings.** The test builds are not signed, so Windows, macOS and Android warn about them. Only continue with a file that you downloaded from this repository.

## Install

These are the steps by hand, for a file in your Downloads folder. After the one-line command you can skip them, but the notes on system versions, firewalls and permissions still apply.

### Linux

Needs a desktop system as new as Ubuntu 24.04, Debian 13 or Fedora 40, with GTK 3. Most desktops have GTK 3 already.

1. Install the app for your user, without `sudo`:

   ```bash
   mkdir -p ~/.local/opt
   tar -xzf ~/Downloads/sharelink-app-linux.tar.gz -C ~/.local/opt
   ```

2. Start it:

   ```bash
   ~/.local/opt/sharelink-app/sharelink_app
   ```

3. Optional: add it to the application menu.

   ```bash
   mkdir -p ~/.local/share/applications
   cat > ~/.local/share/applications/sharelink.desktop << EOF
   [Desktop Entry]
   Type=Application
   Name=Sharelink
   Comment=Send files between your devices
   Exec="$HOME/.local/opt/sharelink-app/sharelink_app"
   Categories=Network;FileTransfer;
   EOF
   ```

If it reports that `libgtk-3.so.0` is missing, install GTK 3. On Ubuntu and Debian: `sudo apt install libgtk-3-0t64`.

If you use a firewall, see [Troubleshooting](#troubleshooting).

### Windows

Made for Windows 10 and 11. You do not need to be an administrator.

1. In Downloads, right-click `sharelink-app-windows.zip` and choose **Extract All**. Do not start the app from inside the zip.
2. Move the extracted folder `sharelink-app` to where you want to keep it. Leave all files in it together, because the app needs them.
3. Open the folder and double-click `sharelink_app.exe`.
4. If Windows says "Windows protected your PC", choose **More info**, then **Run anyway**.
5. If Windows Firewall asks, allow Sharelink on **private networks**. Without this, other devices cannot reach it.

To start it more easily next time, right-click `sharelink_app.exe` and pin it to Start.

Or do steps 1 to 3 in PowerShell:

```powershell
Expand-Archive "$HOME\Downloads\sharelink-app-windows.zip" "$env:LOCALAPPDATA\Programs"
& "$env:LOCALAPPDATA\Programs\sharelink-app\sharelink_app.exe"
```

### macOS

Needs macOS 12 or later on a Mac with Apple silicon (M1 or later). It does not run on Intel Macs. The app up to version 0.1.5 also contained a copy for Intel, which was never tested.

1. Install the app and remove the download block. macOS sets that block because Apple has not checked the app:

   ```bash
   ditto -x -k ~/Downloads/sharelink-app-macos.zip /Applications
   xattr -dr com.apple.quarantine /Applications/sharelink_app.app
   ```

2. Start **sharelink_app** from Applications, or with:

   ```bash
   open /Applications/sharelink_app.app
   ```

3. When macOS asks whether Sharelink may find devices on your local network, choose **Allow**. If you missed the question, turn it on in System Settings → Privacy & Security → Local Network.

If Safari has already unpacked the zip, drag `sharelink_app` from Downloads to Applications, then run only the `xattr` command.

### Android

Needs Android 10 or later on a 64-bit ARM phone.

1. On the phone, [download `sharelink-android.apk`](https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-android.apk), or copy it there.
2. Open it from the Files app or the browser's downloads.
3. The first time, Android says that this source may not install apps. Tap **Settings**, allow it, and go back.
4. Tap **Install**. If Play Protect warns about an unknown app, choose to install it anyway.
5. Open **Sharelink**. When files are first sent or offered, it explains what notifications are for, and Android asks to allow them. With them you can accept or decline files, and pause or cancel a transfer, while you use other apps. If you refuse, transfers still work.

A phone receives files only while Sharelink is open. Some time after you leave the app, Android pauses it, unless a transfer is running. New offers then do not arrive until you open it again.

Afterwards, you can turn the permission from step 3 off again.

With a computer and USB debugging, `adb install sharelink-android.apk` does the same.

#### If the APK download is slow or stops

The APK is about 27 MB (34 MB up to version 0.1.5). Downloads from GitHub can be slow, and can be cut off. A file that is too small does not install: Android then says that there is a problem with the package.

- **In a browser:** open the list of downloads and choose **Resume** or **Retry**. If that fails, delete the file and download it again.
- **With a computer:** this continues where it stopped. Repeat it until it is complete, then copy the file to the phone.

  ```bash
  curl -fL -C - -O https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-android.apk
  ```

- **Check the size:** compare it with the size shown beside the file on the [Releases](https://github.com/infrahomeserver-max/sharelink/releases) page.
- **Check the checksum**, which also finds a damaged file of the right size. Download `SHA256SUMS` from the same release into the same folder. This must say `OK`:

  ```bash
  sha256sum --ignore-missing -c SHA256SUMS
  ```

#### Install over an existing app

Install the new APK over the old app, without uninstalling it. Every release since 0.1.1 has the same signing key, so Android accepts it as an update and your **paired devices and settings stay**. With a computer:

```bash
adb install -r sharelink-android.apk
```

Only the first tests, called v0.1.0-test, and builds from the Actions tab have other keys. Uninstall those first, then pair again.

### Command-line tool

For terminals, scripts and computers without a screen. It uses the same key and paired devices as the app on the same computer, so you pair only once. Use one of them at a time.

**Linux**

```bash
mkdir -p ~/.local/bin
tar -xzf ~/Downloads/sharelink-linux.tar.gz -C ~/.local/bin
sharelink --version
```

**macOS** (Apple silicon)

```bash
mkdir -p ~/.local/bin
tar -xzf ~/Downloads/sharelink-macos.tar.gz -C ~/.local/bin
xattr -d com.apple.quarantine ~/.local/bin/sharelink 2>/dev/null
~/.local/bin/sharelink --version
```

If the terminal says `command not found`, add the folder to your PATH, then open a new terminal. Use `~/.zshrc` on macOS and `~/.bashrc` on most Linux systems:

```bash
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
```

**Windows**: there is nothing to install. Open PowerShell in the folder with the file, and write `.\sharelink` wherever this page says `sharelink`:

```powershell
cd ~\Downloads
.\sharelink --version
```

### Update

From version 0.1.3 on, the app tells you when there is a new version. It asks GitHub at most once a day, when it starts, after a notice about it. GitHub sees your IP address and the time, but nothing about your device. You can turn this off in Settings.

From version 0.2.0 on, the app can also install it: tap **Update**. Nothing is downloaded or installed before that. Sharelink gets the file from GitHub, checks it against `SHA256SUMS`, and continues after a lost connection. Computers then close and reopen Sharelink. If the new version does not start, the old one comes back. Android asks you first, and closes Sharelink, so open it again afterwards.

"Update" is missing if Sharelink is in a folder that you may not change, or that has other files in it. Then, and for older versions, update like this:

If you used the one-line command, close Sharelink and run the command again. By hand, close it, download the new file, and then:

| System | What to do |
|---|---|
| Linux | `rm -r ~/.local/opt/sharelink-app`, then repeat step 1 |
| Windows | Delete the old `sharelink-app` folder, then install the new one in the same place |
| macOS | `rm -r /Applications/sharelink_app.app`, then repeat step 1 |
| Android | [Install the new APK over the old app](#install-over-an-existing-app) |

Your paired devices and settings are kept.

### Uninstall

| System | Remove the app | Its data, if you want that gone too |
|---|---|---|
| Linux | `rm -r ~/.local/opt/sharelink-app` and `rm ~/.local/share/applications/sharelink.desktop` | `~/.local/share/sharelink` |
| Windows | Delete the `sharelink-app` folder. The one-line command puts it in `%LOCALAPPDATA%\Programs`, and adds Sharelink to the Start menu: right-click it there, choose **Open file location** and delete the shortcut | `%LOCALAPPDATA%\sharelink` |
| macOS | Move `sharelink_app` from Applications to the Trash. If it is not there, look in the Applications folder inside your home folder | `~/Library/Application Support/sharelink` |
| Android | Uninstall it like any app | Removed with the app |

The command-line tool is the single file `sharelink`, in `~/.local/bin` if you followed this page. Files you received are never deleted. Also remove the device on every device it was paired with.

## First transfer

Both devices must be on the same Wi-Fi or network, with Sharelink open on both.

**1. Pair, once**

1. On both devices, choose **Pair a device**.
2. Each screen says what the device is called for now, such as "Blue Falcon 42". On one device, tap the other's name under **Nearby devices**.
3. Both show a 6-digit code. If it is the same, choose **It matches** on both.

If the other device does not appear, there are two more ways. Confirm on the first device afterwards.

- **With an Android phone:** choose **Scan QR** on the phone, and point it at the QR code on the other device. The phone asks for the camera then, and not before. Sharelink neither stores nor sends what the camera sees.
- **With a link:** choose **Copy link** on one device and send the link to the other privately. Paste it there under **Pairing link** and choose **Pair**.

**2. Send**

- Choose **Send files** beside the device. For a folder, open the menu next to it and choose **Send a folder**.
- For more than one device, choose **Send to several devices**.
- On Android, you can also use **Share** in another app and choose Sharelink.

**3. Receive**

The other device asks first. Choose **Accept**. Received files are in your Downloads folder, or in **Downloads/Sharelink** on Android. On a computer, you can choose another folder in **Settings**.

If the connection is lost, Sharelink waits and continues by itself. After a pause, or a restart of the sending device, choose **Continue** on either device. On the receiving one, this needs a version after 0.1.5 on both, and it cannot continue what was paused on the other device. If the receiving app was closed, continue on the sending device.

## Command line

**1. Pair, once.** On the first device:

```bash
sharelink pair
```

It shows a link, which works once, for 5 minutes. Share it privately: anyone who has it can ask to pair. On the second device:

```bash
sharelink pair "<link>"
```

Then type `y` on the first device.

**2. Receive.** On the device that should get the files:

```bash
sharelink receive ~/Downloads
```

It asks before accepting. Add `--yes` to accept everything from paired devices.

**3. Send.** On the other device:

```bash
sharelink send <file or folder> --to <device name>
```

If a transfer stops, run the same command again to continue it.

| Command | Purpose |
|---|---|
| `sharelink devices` | List paired devices |
| `sharelink unpair <name>` | Remove a device. The other one is told, and keeps its entry until you remove it there |
| `sharelink pair --with <id>` | Pair by comparing a 6-digit code |
| `sharelink id` | Show this device's ID |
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
| macOS says the app is damaged or cannot be checked | Run the `xattr` command from [macOS](#macos) again |
| `sharelink.exe` says `VCRUNTIME140.dll` is missing | The app brings this file, the command-line tool does not. Install the [Microsoft Visual C++ Redistributable](https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist) (x64) |
| Linux says ``version `GLIBC_2.xx' not found`` | Your system is older than the build. [Build from source](#build-from-source) |
| Android says "App not installed", or that there is a problem with the package | The download may be incomplete: [check it](#if-the-apk-download-is-slow-or-stops). If it is complete, the installed app has another signing key, as the first tests had. Uninstall it, then pair again |
| An Android phone does not receive | Keep Sharelink open on the phone. It cannot receive while closed |
| The command-line tool cannot find the device | Give the address yourself. The receiving device shows a line such as `Listening on 0.0.0.0:51234`. Use that port with its IP address: `--addr 192.168.1.20:51234`. This works for `pair` and `send` |

## Your data

Your key, paired devices, settings and history stay on your device, in the folder listed under [Uninstall](#uninstall). Nothing is sent anywhere except the files you send to a paired device.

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
- There are no builds for ARM computers with Linux or Windows, for 32-bit phones, or for iPhones.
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

**App.** Also needs [Flutter](https://docs.flutter.dev/get-started/install) 3.50.3, with its tools for the system you build for, and `rustup`. Flutter builds the Rust part by itself. On Ubuntu, first run `sudo apt install clang cmake ninja-build libgtk-3-dev`.

```bash
cd app
flutter pub get --enforce-lockfile
flutter build linux --release     # or: windows, macos
flutter build apk --release --target-platform android-arm64
```

The Android build needs Java 21.

**Tests**

```bash
cargo test --workspace --locked
cd app && flutter test
```

**Where things are:** `crates/` has the Rust core and the command-line tool, `app/` the Flutter app, `scripts/` the checks and measurements, and `docs/` the design.

### Publish a version

For maintainers: [docs/RELEASING.md](docs/RELEASING.md) has every step. A pushed tag such as `v0.1.1` builds and tests everything, then publishes it. What changed in each version is in the [changelog](CHANGELOG.md).

## Plans

Next are trials on real devices, transfers over a phone hotspot, and signed installer packages. See the [plan](docs/PLAN.md).

## License

[Apache-2.0](LICENSE). The libraries it uses are listed in [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md).
