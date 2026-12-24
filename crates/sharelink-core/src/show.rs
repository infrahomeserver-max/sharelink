//! Shows a received file in the system's file manager, without opening it.
//!
//! Another device chose the file's name, so programs are started directly and
//! never through a shell, and get the name only as part of a full path.

use std::io::{Error, ErrorKind, Result};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};

/// Shows the file, or its folder if the system cannot point at a file. May
/// take a moment. Does nothing on Android, where the app has to ask the system.
pub fn show_in_folder(path: &Path) -> Result<()> {
    let path = checked(path)?;
    show(&path)
}

/// Where the source code is.
pub const SOURCE_URL: &str = "https://github.com/infrahomeserver-max/sharelink";

/// Opens one of the project's own pages in the browser, and no other address.
/// Not for Android, where the app has to ask the system.
pub fn open_page(url: &str) -> Result<()> {
    if !is_own_page(url) {
        return Err(Error::new(
            ErrorKind::InvalidInput,
            "this page cannot be opened",
        ));
    }
    browse(url)
}

fn is_own_page(url: &str) -> bool {
    let plain = |c: char| c.is_ascii_alphanumeric() || "/-_.".contains(c);
    url.strip_prefix(SOURCE_URL).is_some_and(|rest| {
        (rest.is_empty() || rest.starts_with('/'))
            && rest.chars().all(plain)
            && !rest.contains("..")
    })
}

#[cfg(windows)]
fn browse(url: &str) -> Result<()> {
    let windows = std::env::var_os("SystemRoot").unwrap_or_else(|| r"C:\Windows".into());
    let mut open = Command::new(Path::new(&windows).join(r"System32\rundll32.exe"));
    start(open.arg("url.dll,FileProtocolHandler").arg(url)).map(forget)
}

#[cfg(target_os = "macos")]
fn browse(url: &str) -> Result<()> {
    start(Command::new("/usr/bin/open").arg(url)).map(forget)
}

#[cfg(target_os = "android")]
fn browse(_: &str) -> Result<()> {
    Ok(())
}

#[cfg(all(unix, not(target_os = "macos"), not(target_os = "android")))]
fn browse(url: &str) -> Result<()> {
    start(Command::new("xdg-open").arg(url)).map(forget)
}

/// A full path to something that exists, in the form that file managers expect.
fn checked(path: &Path) -> Result<PathBuf> {
    let odd = |c: char| c.is_control() || (cfg!(windows) && c == '"');
    let text = path.to_string_lossy();
    if !path.is_absolute() || text.contains(odd) {
        return Err(Error::new(
            ErrorKind::InvalidInput,
            "this file cannot be shown",
        ));
    }
    // Not where a link leads to: the link itself is what was asked for.
    path.symlink_metadata().map_err(|e| match e.kind() {
        ErrorKind::NotFound => Error::new(e.kind(), "the file was moved or deleted"),
        _ => e,
    })?;
    // Windows' file manager needs its own kind of slashes.
    Ok(path.components().collect())
}

fn start(command: &mut Command) -> Result<Child> {
    let command = command.stdin(Stdio::null()).stdout(Stdio::null());
    command.stderr(Stdio::null()).spawn()
}

/// Some systems keep a list of ended programs until someone asks for the result.
fn forget(mut child: Child) {
    std::thread::spawn(move || drop(child.wait()));
}

#[cfg(windows)]
fn show(path: &Path) -> Result<()> {
    use std::ffi::OsString;
    use std::os::windows::process::CommandExt;

    // By its full path, so that no other program of that name is started.
    let windows = std::env::var_os("SystemRoot").unwrap_or_else(|| r"C:\Windows".into());
    // Explorer reads its arguments in its own way: only the path is quoted.
    // The path has no quotes itself, which is checked.
    let mut argument = OsString::from("/select,\"");
    argument.push(path);
    argument.push("\"");
    let mut explorer = Command::new(Path::new(&windows).join("explorer.exe"));
    // Its result says nothing: it also reports failure when all went well.
    start(explorer.raw_arg(argument)).map(forget)
}

#[cfg(target_os = "macos")]
fn show(path: &Path) -> Result<()> {
    start(Command::new("/usr/bin/open").arg("-R").arg(path)).map(forget)
}

#[cfg(target_os = "android")]
fn show(_: &Path) -> Result<()> {
    Ok(())
}

#[cfg(all(unix, not(target_os = "macos"), not(target_os = "android")))]
fn show(path: &Path) -> Result<()> {
    // Most file managers offer this, and select the file.
    let mut ask = Command::new("dbus-send");
    ask.args([
        "--session",
        "--print-reply",
        "--reply-timeout=5000",
        "--dest=org.freedesktop.FileManager1",
        "/org/freedesktop/FileManager1",
        "org.freedesktop.FileManager1.ShowItems",
    ]);
    ask.arg(format!("array:string:{}", file_uri(path)));
    ask.arg("string:");
    if start(&mut ask)
        .and_then(|mut c| c.wait())
        .is_ok_and(|s| s.success())
    {
        return Ok(());
    }
    // Only ever the folder: opening the file itself could run it.
    let folder = path.parent().unwrap_or(path);
    start(Command::new("xdg-open").arg(folder)).map(forget)
}

/// Everything but the plainest characters is encoded, also the commas that
/// separate list items for `dbus-send`.
#[cfg(all(unix, not(target_os = "macos"), not(target_os = "android")))]
fn file_uri(path: &Path) -> String {
    use std::fmt::Write;
    use std::os::unix::ffi::OsStrExt;

    let mut uri = String::from("file://");
    for &byte in path.as_os_str().as_bytes() {
        if byte.is_ascii_alphanumeric() || b"/-_.~".contains(&byte) {
            uri.push(byte.into());
        } else {
            // Writing to a string cannot fail.
            let _ = write!(uri, "%{byte:02X}");
        }
    }
    uri
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_full_paths_to_existing_files_are_shown() {
        let here = std::env::current_exe().unwrap();
        assert_eq!(checked(&here).unwrap(), here);
        let missing = checked(&here.with_file_name("not there")).unwrap_err();
        assert_eq!(missing.to_string(), "the file was moved or deleted");
        for bad in ["", "a.jpg", "-R", "../a.jpg"] {
            let kind = checked(Path::new(bad)).unwrap_err().kind();
            assert_eq!(kind, ErrorKind::InvalidInput, "{bad}");
        }
        let odd = checked(&here.with_file_name("a\nb")).unwrap_err();
        assert_eq!(odd.kind(), ErrorKind::InvalidInput);
    }

    #[test]
    fn only_our_own_pages_are_opened() {
        assert!(is_own_page(SOURCE_URL));
        assert!(is_own_page(&format!(
            "{SOURCE_URL}/releases/tag/v0.1.0-rc.1"
        )));
        for bad in ["", "https://example.com", "file:///etc/passwd", "-x"] {
            assert!(!is_own_page(bad), "{bad}");
        }
        for rest in ["-other", ".evil.com", "/a b", "/a&b", "/../../x", "/\"x"] {
            assert!(!is_own_page(&format!("{SOURCE_URL}{rest}")), "{rest}");
        }
    }

    #[cfg(windows)]
    #[test]
    fn quotes_cannot_end_the_argument() {
        let odd = checked(Path::new(r#"C:\a" /b"#)).unwrap_err();
        assert_eq!(odd.kind(), ErrorKind::InvalidInput);
        let exe = std::env::current_exe().unwrap();
        let slashes = exe.to_str().unwrap().replace('\\', "/");
        assert_eq!(checked(Path::new(&slashes)).unwrap(), exe);
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn names_cannot_add_list_items() {
        let uri = file_uri(Path::new("/in/a, file:x%é.jpg"));
        assert_eq!(uri, "file:///in/a%2C%20file%3Ax%25%C3%A9.jpg");
    }
}
