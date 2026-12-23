//! Encrypts small secrets with the operating system ("sealing"), so that a
//! copy of the file they are in is useless elsewhere. This does not protect
//! against other programs of the same user. See docs/adr/0001.
//!
//! All unsafe code is in the module `dpapi`, which exists only on Windows.

use std::fmt::Debug;
use std::io::Result;
use std::sync::Arc;

#[cfg(windows)]
#[allow(unsafe_code)]
mod dpapi;

pub trait Sealer: Debug + Send + Sync {
    /// May replace the system's key, so anything sealed before is lost.
    fn seal(&self, secret: &[u8]) -> Result<Vec<u8>>;

    /// Fails if the data was changed, or sealed by another user or device.
    fn open(&self, sealed: &[u8]) -> Result<Vec<u8>>;
}

/// The system's own encryption. None where file permissions are used instead,
/// and on Android, where the app provides it.
pub fn system() -> Option<Arc<dyn Sealer>> {
    #[cfg(windows)]
    return Some(Arc::new(dpapi::Dpapi));
    #[cfg(not(windows))]
    None
}
