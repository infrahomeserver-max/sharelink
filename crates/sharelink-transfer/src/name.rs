//! Turns a path sent by a peer into a safe one inside the receive folder.

use crate::{Error, Result};
use std::path::{Path, PathBuf};
use std::{fs, io};

/// Starts the names of our own files. A peer cannot use it.
pub(crate) const TEMP_PREFIX: &str = ".sharelink-";

const MAX_PATH: usize = 4096;
const MAX_COMPONENT: usize = 255;

/// Checks a peer's path and returns components that are safe on this platform.
pub fn safe_components(path: &str) -> Result<Vec<String>> {
    components(path, cfg!(windows))
}

fn components(path: &str, windows: bool) -> Result<Vec<String>> {
    if path.is_empty() || path.len() > MAX_PATH {
        return Err(Error::Invalid("path length"));
    }
    path.split('/').map(|c| component(c, windows)).collect()
}

fn component(name: &str, windows: bool) -> Result<String> {
    // An empty component also covers absolute paths.
    if name.is_empty() || name == "." || name == ".." {
        return Err(Error::Invalid("path component"));
    }
    if name.len() > MAX_COMPONENT {
        return Err(Error::Invalid("file name length"));
    }
    if name.contains('\0') {
        return Err(Error::Invalid("file name character"));
    }
    let bad = |c: char| {
        c.is_control()
            || c == '\\'
            || (windows && matches!(c, '<' | '>' | ':' | '"' | '|' | '?' | '*'))
    };
    let mut out: String = name.chars().map(|c| if bad(c) { '_' } else { c }).collect();
    // Case is ignored, since some disks ignore it too.
    if out.to_ascii_lowercase().starts_with(TEMP_PREFIX) {
        out.insert(0, '_');
    }
    if windows {
        if out.ends_with(['.', ' ']) {
            out.pop();
            out.push('_');
        }
        let stem = out
            .split('.')
            .next()
            .unwrap_or("")
            .trim_end()
            .to_uppercase();
        let numbered = ["COM", "LPT"].iter().any(|p| {
            stem.strip_prefix(p).is_some_and(|rest| {
                let mut chars = rest.chars();
                matches!(chars.next(), Some('0'..='9' | '¹' | '²' | '³')) && chars.next().is_none()
            })
        });
        if numbered || matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL") {
            out.insert(0, '_');
        }
    }
    Ok(out)
}

/// Creates the folders above a file, refusing to pass through a link.
pub fn prepare_parent(root: &Path, components: &[String]) -> Result<PathBuf> {
    let mut dir = root.to_path_buf();
    let parents = components.split_last().map_or(&[][..], |(_, rest)| rest);
    for part in parents {
        dir.push(part);
        match fs::create_dir(&dir) {
            Ok(()) => {}
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {
                // Unlike `metadata`, this does not follow links.
                if !fs::symlink_metadata(&dir)?.is_dir() {
                    return Err(Error::Invalid("path passes through a link or file"));
                }
            }
            Err(e) => return Err(e.into()),
        }
    }
    Ok(dir)
}

/// Moves a finished file into place under a free name. Never overwrites.
pub fn place(part: &Path, dir: &Path, name: &str) -> Result<PathBuf> {
    let (stem, ext) = match name.rfind('.') {
        Some(dot) if dot > 0 => name.split_at(dot),
        _ => (name, ""),
    };
    for n in 0..10_000 {
        let dest = match n {
            0 => dir.join(name),
            n => dir.join(format!("{stem} ({n}){ext}")),
        };
        // Creating the file claims the name, so another program cannot take it
        // between the check and the move.
        match fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&dest)
        {
            Ok(claimed) => {
                drop(claimed);
                if let Err(e) = fs::rename(part, &dest) {
                    let _ = fs::remove_file(&dest);
                    return Err(e.into());
                }
                return Ok(dest);
            }
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e.into()),
        }
    }
    Err(io::Error::new(io::ErrorKind::AlreadyExists, "no free file name").into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_that_escape_are_refused() {
        let long = "x".repeat(256);
        for bad in [
            "",
            "/",
            "/etc/passwd",
            "../x",
            "a/../../x",
            "a//b",
            "a/",
            "./a",
            "a\0b",
            &long,
        ] {
            for windows in [false, true] {
                assert!(components(bad, windows).is_err(), "{bad:?}");
            }
        }
    }

    #[test]
    fn backslashes_never_separate() {
        assert_eq!(components("..\\..\\x", false).unwrap(), [".._.._x"]);
        assert_eq!(components("C:\\x", true).unwrap(), ["C__x"]);
    }

    #[test]
    fn a_peer_cannot_name_our_own_files() {
        for windows in [false, true] {
            let got = components("a/.ShareLink-1.done", windows).unwrap();
            assert_eq!(got, ["a", "_.ShareLink-1.done"]);
        }
    }

    #[test]
    fn windows_names_are_adjusted_only_there() {
        let cases = [
            ("CON", "_CON"),
            ("nul.txt", "_nul.txt"),
            ("com1", "_com1"),
            ("COM10", "COM10"),
            ("a.", "a_"),
            ("file:stream", "file_stream"),
            ("normal.txt", "normal.txt"),
        ];
        for (input, expected) in cases {
            assert_eq!(components(input, true).unwrap(), [expected]);
            assert_eq!(components(input, false).unwrap(), [input]);
        }
    }
}
