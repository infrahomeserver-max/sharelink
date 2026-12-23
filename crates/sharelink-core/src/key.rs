//! The file with this device's private key (SPEC 5.1).
//!
//! With a sealer, it holds a version byte and the sealed key. Without one, it
//! holds the 32 bytes of the key, and its permissions protect it. A key is
//! created only if there is no file: one that cannot be read is an error, since
//! a new key would silently end every pairing.

use crate::store::write_private;
use sharelink_net::SecretKey;
use sharelink_seal::Sealer;
use std::fmt;
use std::fs::{self, File, OpenOptions};
use std::hint::black_box;
use std::io::{Error, ErrorKind, Read, Result};
use std::path::Path;

const FILE: &str = "device.key";
/// Holds a new file until it is complete.
const TEMP: &str = "device.key.tmp";
/// Locked while the key is loaded, so that two programs that start together do
/// not both create one.
const LOCK: &str = "device.key.lock";
const LENGTH: usize = 32;
const SEALED: u8 = 1;
/// Far more than any system adds when sealing.
const LONGEST: u64 = 16 * 1024;

#[derive(Debug)]
pub enum KeyError {
    /// There is a key, but it cannot or must not be used. Trying again may help.
    /// If not, only `Store::start_over` does.
    Unreadable(String),
    /// Something else failed. The key, if there is one, is unchanged.
    Io(Error),
}

impl fmt::Display for KeyError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unreadable(reason) => write!(f, "this device's key cannot be used: {reason}"),
            Self::Io(e) => write!(f, "this device's key could not be loaded or saved: {e}"),
        }
    }
}

impl std::error::Error for KeyError {}

impl From<Error> for KeyError {
    fn from(e: Error) -> Self {
        Self::Io(e)
    }
}

/// Bytes that are cleared when dropped, as far as safe code can.
struct Secret(Vec<u8>);

impl Drop for Secret {
    fn drop(&mut self) {
        self.0.fill(0);
        black_box(&self.0);
    }
}

#[cfg(unix)]
pub(crate) fn exists(folder: &Path) -> bool {
    fs::symlink_metadata(folder.join(FILE)).is_ok()
}

pub(crate) fn load(
    folder: &Path,
    sealer: Option<&dyn Sealer>,
) -> std::result::Result<SecretKey, KeyError> {
    let _lock = lock(folder)?;
    // Left over from a crash. The real file is still the old one, or missing.
    remove(&folder.join(TEMP))?;
    let Some(data) = read(folder)? else {
        let key = SecretKey::generate();
        save(folder, &Secret(key.to_bytes().to_vec()), sealer)?;
        return Ok(key);
    };
    let plain = data.0.len() == LENGTH;
    let secret = if plain { data } else { open(&data.0, sealer)? };
    let mut bytes = [0; LENGTH];
    bytes.copy_from_slice(&secret.0);
    let key = SecretKey::from_bytes(&bytes);
    bytes.fill(0);
    black_box(&bytes);
    if plain && sealer.is_some() {
        // From a version that did not seal it.
        save(folder, &secret, sealer)?;
    }
    Ok(key)
}

/// Deletes the key. The next `load` creates another.
pub(crate) fn delete(folder: &Path) -> Result<()> {
    let _lock = lock(folder)?;
    remove(&folder.join(TEMP))?;
    remove(&folder.join(FILE))
}

pub(crate) fn remove(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Err(e) if e.kind() != ErrorKind::NotFound => Err(e),
        _ => Ok(()),
    }
}

/// The result has the right length.
fn open(data: &[u8], sealer: Option<&dyn Sealer>) -> std::result::Result<Secret, KeyError> {
    let unreadable = |reason: &str| KeyError::Unreadable(reason.into());
    let (version, sealed) = data
        .split_first()
        .ok_or_else(|| unreadable("its file is empty"))?;
    if *version != SEALED {
        return Err(unreadable("its file is damaged, or from a newer version"));
    }
    let sealer = sealer.ok_or_else(|| unreadable("it was encrypted on another system"))?;
    let secret = sealer
        .open(sealed)
        .map(Secret)
        .map_err(|e| KeyError::Unreadable(format!("the system could not decrypt it ({e})")))?;
    if secret.0.len() != LENGTH {
        return Err(unreadable("its file is damaged"));
    }
    Ok(secret)
}

/// Writes the file in one step. A crash leaves the old file or the new one.
fn save(folder: &Path, secret: &Secret, sealer: Option<&dyn Sealer>) -> Result<()> {
    let (temp, path) = (folder.join(TEMP), folder.join(FILE));
    let written = (|| {
        let data = match sealer {
            Some(sealer) => {
                let mut data = vec![SEALED];
                data.extend(sealer.seal(&secret.0)?);
                data
            }
            None => secret.0.clone(),
        };
        let data = Secret(data);
        write_private(&temp, &data.0)?;
        // Before the old file goes, the new one must work.
        let saved = Secret(fs::read(&temp)?);
        let same = match sealer {
            Some(sealer) => {
                let sealed = saved.0.get(1..).unwrap_or_default();
                Secret(sealer.open(sealed)?).0 == secret.0
            }
            None => saved.0 == secret.0,
        };
        if !same {
            return Err(Error::other("the saved key does not match"));
        }
        fs::rename(&temp, &path)
    })();
    if written.is_err() {
        let _ = fs::remove_file(&temp);
    }
    written?;
    // Makes the new name last through a power failure.
    #[cfg(unix)]
    File::open(folder)?.sync_all()?;
    Ok(())
}

/// None if there is no key yet.
fn read(folder: &Path) -> std::result::Result<Option<Secret>, KeyError> {
    let path = folder.join(FILE);
    match fs::symlink_metadata(&path) {
        Ok(found) if !found.is_file() => {
            return Err(KeyError::Unreadable("it is not a plain file".into()));
        }
        Ok(_) => {}
        Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e.into()),
    }
    let file = File::open(&path)?;
    #[cfg(unix)]
    check_private(folder, &file)?;
    let mut data = Secret(Vec::new());
    file.take(LONGEST + 1).read_to_end(&mut data.0)?;
    if data.0.len() as u64 > LONGEST {
        return Err(KeyError::Unreadable("its file is damaged".into()));
    }
    Ok(Some(data))
}

/// Refuses a key that others could have read or replaced. It is not repaired,
/// because it may no longer be secret.
#[cfg(unix)]
fn check_private(folder: &Path, file: &File) -> std::result::Result<(), KeyError> {
    use std::os::unix::fs::MetadataExt;
    let (folder, file) = (fs::metadata(folder)?, file.metadata()?);
    if (folder.mode() | file.mode()) & 0o077 != 0 {
        let reason = "other users of this computer can open its file or folder, so it may no \
                      longer be secret. The file needs mode 600, and its folder 700";
        return Err(KeyError::Unreadable(reason.into()));
    }
    if folder.uid() != file.uid() {
        let reason = "its file belongs to another user";
        return Err(KeyError::Unreadable(reason.into()));
    }
    Ok(())
}

/// Held until the returned file is dropped.
fn lock(folder: &Path) -> Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create(true).truncate(false);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let file = options.open(folder.join(LOCK))?;
    match file.lock() {
        // Not every system has locks. Android runs the app only once anyway.
        Err(e) if e.kind() != ErrorKind::Unsupported => Err(e),
        _ => Ok(file),
    }
}
