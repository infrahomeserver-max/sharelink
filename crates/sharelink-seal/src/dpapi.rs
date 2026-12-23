//! Windows Data Protection API. The only module with unsafe code outside the
//! generated bridge.
//!
//! Windows encrypts for the current user, with a key made from their logon.
//! `CRYPTPROTECT_LOCAL_MACHINE` must never be set here: every user of the
//! computer could then decrypt the data.
//!
//! Both functions have the same shape: they read one buffer, and return
//! another that Windows allocated and that we must free with `LocalFree`.

use crate::Sealer;
use std::io::{Error, ErrorKind, Result};
use std::ptr::{null, null_mut};
use windows_sys::Win32::Foundation::LocalFree;
use windows_sys::Win32::Security::Cryptography::{
    CRYPT_INTEGER_BLOB, CRYPTPROTECT_UI_FORBIDDEN, CryptProtectData, CryptUnprotectData,
};

#[derive(Debug)]
pub struct Dpapi;

impl Sealer for Dpapi {
    fn seal(&self, secret: &[u8]) -> Result<Vec<u8>> {
        let input = input(secret)?;
        let mut output = Output::empty();
        // SAFETY: `input` points to `secret`, which lives until the call returns and
        // is only read. `output` is valid for writing. The null pointers stand for
        // options that Windows documents as optional.
        let ok = unsafe {
            CryptProtectData(
                &input,
                null(),
                null(),
                null(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output.0,
            )
        };
        output.take(ok)
    }

    fn open(&self, sealed: &[u8]) -> Result<Vec<u8>> {
        let input = input(sealed)?;
        let mut output = Output::empty();
        // SAFETY: as in `seal`. The second argument would return the description,
        // and may be null.
        let ok = unsafe {
            CryptUnprotectData(
                &input,
                null_mut(),
                null(),
                null(),
                null(),
                CRYPTPROTECT_UI_FORBIDDEN,
                &mut output.0,
            )
        };
        output.take(ok)
    }
}

/// Describes a buffer that Windows only reads, although the type says `*mut`.
fn input(data: &[u8]) -> Result<CRYPT_INTEGER_BLOB> {
    let length = u32::try_from(data.len()).map_err(|_| Error::from(ErrorKind::InvalidInput))?;
    Ok(CRYPT_INTEGER_BLOB {
        cbData: length,
        pbData: data.as_ptr().cast_mut(),
    })
}

/// A buffer allocated by Windows, or null. Cleared and freed when dropped.
struct Output(CRYPT_INTEGER_BLOB);

impl Output {
    fn empty() -> Self {
        Self(CRYPT_INTEGER_BLOB {
            cbData: 0,
            pbData: null_mut(),
        })
    }

    /// Copies the data. `ok` is what the call returned, which must be the last
    /// call to Windows, since the reason for a failure is asked for here.
    fn take(self, ok: i32) -> Result<Vec<u8>> {
        if ok == 0 {
            return Err(Error::last_os_error());
        }
        if self.0.pbData.is_null() {
            return Err(Error::from(ErrorKind::InvalidData));
        }
        // SAFETY: the call succeeded, so Windows set the pointer to `cbData` initialized
        // bytes. Nothing else uses them, and they are freed only when `self` is dropped.
        let data = unsafe { std::slice::from_raw_parts(self.0.pbData, self.0.cbData as usize) };
        Ok(data.to_vec())
    }
}

impl Drop for Output {
    fn drop(&mut self) {
        if self.0.pbData.is_null() {
            return;
        }
        for i in 0..self.0.cbData as usize {
            // SAFETY: inside the buffer of `cbData` bytes that Windows allocated.
            // Volatile, so that clearing it is not optimized away.
            unsafe { self.0.pbData.add(i).write_volatile(0) };
        }
        // SAFETY: allocated by Windows for the caller to free with `LocalFree`, and
        // freed only here.
        unsafe { LocalFree(self.0.pbData.cast()) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opens_what_it_sealed() {
        for secret in [&[7; 32][..], b"x"] {
            let sealed = Dpapi.seal(secret).unwrap();
            assert!(!sealed.windows(secret.len().max(4)).any(|w| w == secret));
            assert_eq!(Dpapi.open(&sealed).unwrap(), secret);
        }
    }

    #[test]
    fn refuses_changed_data() {
        let sealed = Dpapi.seal(&[7; 32]).unwrap();
        let mut changed = sealed.clone();
        *changed.last_mut().unwrap() ^= 1;
        assert!(Dpapi.open(&changed).is_err());
        assert!(Dpapi.open(&sealed[..sealed.len() / 2]).is_err());
        assert!(Dpapi.open(b"").is_err());
        assert!(Dpapi.open(b"nonsense").is_err());
    }
}
