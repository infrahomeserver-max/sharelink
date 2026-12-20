//! Append-only record of the chunks that have been received.
//!
//! Layout: a header identifying the transfer, then 44-byte records of chunk
//! index (8), chunk hash (32) and checksum (4). The checksum is the start of
//! the BLAKE3 hash of the rest of the record.
//!
//! A clean stop adds a marker record. If the marker is the last record, the
//! data file was flushed before it, so the journal can be trusted.

use crate::{Error, Hash, Result};
use std::fs::{File, OpenOptions, TryLockError};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::Path;

const RECORD: usize = 44;
const CLEAN: u64 = u64::MAX;

pub struct Journal {
    file: File,
}

pub struct Loaded {
    pub journal: Journal,
    pub records: Vec<(u64, Hash)>,
    pub clean: bool,
}

impl Journal {
    /// Opens or creates a journal and locks it. A journal with another header
    /// is started again.
    pub fn open(path: &Path, header: &[u8]) -> Result<Loaded> {
        let mut file = OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(path)?;
        match file.try_lock() {
            Ok(()) => {}
            Err(TryLockError::WouldBlock) => return Err(Error::Busy),
            Err(TryLockError::Error(e)) => return Err(e.into()),
        }

        let mut bytes = Vec::new();
        file.read_to_end(&mut bytes)?;

        let mut records = Vec::new();
        let mut clean = false;
        let mut valid = header.len();
        if let Some(body) = bytes.strip_prefix(header) {
            for record in body.as_chunks::<RECORD>().0 {
                // Nothing after a damaged record can be trusted.
                let Some((index, hash)) = decode(record) else {
                    break;
                };
                valid += RECORD;
                clean = index == CLEAN;
                if !clean {
                    records.push((index, hash));
                }
            }
            file.set_len(valid as u64)?;
        } else {
            file.set_len(0)?;
            file.seek(SeekFrom::Start(0))?;
            file.write_all(header)?;
        }
        file.seek(SeekFrom::Start(valid as u64))?;
        Ok(Loaded {
            journal: Self { file },
            records,
            clean,
        })
    }

    pub fn append(&mut self, index: u64, hash: &Hash) -> Result<()> {
        Ok(self.file.write_all(&encode(index, hash))?)
    }

    /// Call only after the data file has been flushed to disk.
    pub fn mark_clean(&mut self) -> Result<()> {
        self.append(CLEAN, &[0; 32])?;
        Ok(self.file.sync_all()?)
    }
}

fn encode(index: u64, hash: &Hash) -> [u8; RECORD] {
    let mut out = [0; RECORD];
    out[..8].copy_from_slice(&index.to_le_bytes());
    out[8..40].copy_from_slice(hash);
    let sum = blake3::hash(&out[..40]);
    out[40..].copy_from_slice(&sum.as_bytes()[..4]);
    out
}

fn decode(record: &[u8; RECORD]) -> Option<(u64, Hash)> {
    if blake3::hash(&record[..40]).as_bytes()[..4] != record[40..] {
        return None;
    }
    let index = u64::from_le_bytes(record[..8].try_into().ok()?);
    Some((index, record[8..40].try_into().ok()?))
}
