# Installing in detail

The [README](../README.md#install) has the quick way. This page is for installing by hand, checking downloads, test builds, updating by hand and uninstalling.

- [The one-line commands](#the-one-line-commands)
- [Files](#files) · [Check a download](#check-a-download) · [Test builds](#test-builds)
- [Linux](#linux) · [Windows](#windows) · [macOS](#macos) · [Android](#android) · [Command-line tool](#command-line-tool)
- [Update by hand](#update-by-hand) · [Uninstall](#uninstall)

## The one-line commands

They install the newest release for your user, without administrator rights.

- **Every version before 1.0.0 is a test version.** The commands install the newest one, also if GitHub marks it "Pre-release", and say which it is. From 1.0.0 on, they leave pre-releases out.
- **For a certain version**, such as `v0.1.1`, end the command with `| SHARELINK_VERSION=v0.1.1 sh` on Linux and macOS, or first run `$env:SHARELINK_VERSION = 'v0.1.1'` in PowerShell.
- **The scripts check the download** against the release's `SHA256SUMS`, and stop if it does not match. This finds damaged and swapped files. It cannot prove who made them, because the builds for computers are not signed yet.
- **Windows and macOS do not show their usual warning** about unsigned programs for files that a script downloads. If you want to see it, download by hand.
- **You can read them first:** [install.sh](../install.sh) and [install.ps1](../install.ps1).

## Files

| Your system | App | Command-line tool |
|---|---|---|
| **Linux**, 64-bit Intel/AMD | `sharelink-app-linux.tar.gz` | `sharelink-linux.tar.gz` |
| **Windows**, 64-bit Intel/AMD | `sharelink-app-windows.zip` | `sharelink.exe` |
| **macOS**, Apple silicon (M1 or later) | `sharelink-app-macos.zip` | `sharelink-macos.tar.gz` |
| **Android 10 or later**, 64-bit ARM (most phones) | `sharelink-android.apk` | |

They are on the [Releases](https://github.com/infrahomeserver-max/sharelink/releases) page, under *Assets* of each version.

**About the warnings.** The builds for computers are not signed, so Windows and macOS warn about them. Android warns about every app from outside its store. Only continue with a file that you downloaded from this repository.

## Check a download

Each release has a file `SHA256SUMS`. Put it in the same folder as your download.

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

## Test builds

Every change is built for all systems. These builds are newer than the last release, less tested, and have no `SHA256SUMS`. The Android one has another signing key than the releases, so Android does not install it over a release.

1. Sign in to GitHub, which it requires for these files, and open the [Actions](https://github.com/infrahomeserver-max/sharelink/actions) tab. Any free account works.
2. Choose the newest run of **CI** on `main` with a green tick.
3. Under **Artifacts**, download the entry for your system, such as `sharelink-app-linux` or `sharelink-android`. Builds are kept for 30 days.
4. GitHub wraps every artifact in a zip. Unpack that once to get the file named in the table above.

## Linux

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

If you use a firewall, see [Troubleshooting](../README.md#troubleshooting).

## Windows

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

## macOS

Needs macOS 12 or later on a Mac with Apple silicon (M1 or later). It does not run on Intel Macs.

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

## Android

Needs Android 10 or later on a 64-bit ARM phone.

1. On the phone, [download the newest APK](https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-android.apk), or copy it there.
2. Open it from the Files app or the browser's downloads.
3. The first time, Android says that this source may not install apps. Tap **Settings**, allow it, and go back. Afterwards, you can turn this off again.
4. Tap **Install**. If Play Protect warns about an unknown app, choose to install it anyway.
5. Open **Sharelink**. When files are first sent or offered, it explains what notifications are for, and Android asks to allow them. With them you can accept or decline files, and pause or cancel a transfer, while you use other apps. If you refuse, transfers still work.

With a computer and USB debugging, `adb install sharelink-android.apk` does the same.

### If the APK download is slow or stops

The APK is about 27 MB. Downloads from GitHub can be slow, and can be cut off. A file that is too small does not install: Android then says that there is a problem with the package.

- **In a browser:** open the list of downloads and choose **Resume** or **Retry**. If that fails, delete the file and download it again.
- **With a computer:** this continues where it stopped. Repeat it until it is complete, then copy the file to the phone.

  ```bash
  curl -fL -C - -O https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-android.apk
  ```

- **Check it:** compare the size with the one on the [Releases](https://github.com/infrahomeserver-max/sharelink/releases) page, or [check the checksum](#check-a-download).

### Install over an existing app

Install the new APK over the old app, without uninstalling it. Every release since 0.1.1 has the same signing key, so Android accepts it as an update and your **paired devices and settings stay**. With a computer:

```bash
adb install -r sharelink-android.apk
```

Only the first tests, called v0.1.0-test, and [test builds](#test-builds) have other keys. Uninstall those first, then pair again.

## Command-line tool

For terminals, scripts and computers without a screen. It uses the same key and paired devices as the app on the same computer, so you pair only once. Use one of them at a time.

**Linux and macOS**, in one line:

```bash
curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.sh | sh -s -- --cli
```

**Linux**, by hand:

```bash
mkdir -p ~/.local/bin
tar -xzf ~/Downloads/sharelink-linux.tar.gz -C ~/.local/bin
sharelink --version
```

**macOS** (Apple silicon), by hand:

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

**Windows**: there is nothing to install. Open PowerShell in the folder with the file, and write `.\sharelink` wherever the README says `sharelink`:

```powershell
cd ~\Downloads
.\sharelink --version
```

## Update by hand

From version 0.2.0 on, the app installs new versions itself when you tap **Update**. It can't if it is in a folder that you may not change, or that has other files in it. Then, and for older versions, close Sharelink and run the one-line command again. Or download the new file, and then:

| System | What to do |
|---|---|
| Linux | `rm -r ~/.local/opt/sharelink-app`, then repeat step 1 |
| Windows | Delete the old `sharelink-app` folder, then install the new one in the same place |
| macOS | `rm -r /Applications/sharelink_app.app`, then repeat step 1 |
| Android | [Install the new APK over the old app](#install-over-an-existing-app) |

Your paired devices and settings are kept.

## Uninstall

| System | Remove the app | Its data, if you want that gone too |
|---|---|---|
| Linux | `rm -r ~/.local/opt/sharelink-app` and `rm ~/.local/share/applications/sharelink.desktop` | `~/.local/share/sharelink` |
| Windows | Delete the `sharelink-app` folder. The one-line command puts it in `%LOCALAPPDATA%\Programs`, and adds Sharelink to the Start menu: right-click it there, choose **Open file location** and delete the shortcut | `%LOCALAPPDATA%\sharelink` |
| macOS | Move `sharelink_app` from Applications to the Trash. If it is not there, look in the Applications folder inside your home folder | `~/Library/Application Support/sharelink` |
| Android | Uninstall it like any app | Removed with the app |

The command-line tool is the single file `sharelink`, in `~/.local/bin` if you followed this page. Files you received are never deleted. Also remove the device on every device it was paired with.
