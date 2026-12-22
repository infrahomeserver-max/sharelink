//! Remembers which files of an unfinished transfer are already in place, so
//! that they are not received again after an interruption.
//!
//! One line per file: checksum, file index and path inside the receive folder,
//! separated by tabs. The checksum is the start of the BLAKE3 hash of the rest.

use crate::{FileMeta, Result, name};
use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};

pub struct Finished {
    root: PathBuf,
    path: PathBuf,
    file: Option<File>,
    done: BTreeMap<u32, String>,
}

impl Finished {
    /// Loads the record of a transfer. Creates nothing.
    pub fn load(root: &Path, peer: &[u8; 32], transfer_id: &[u8; 16]) -> Result<Self> {
        let id = record_id(peer, transfer_id);
        let path = root.join(format!("{}{id}.done", name::TEMP_PREFIX));
        let bytes = match fs::symlink_metadata(&path) {
            Ok(meta) if meta.is_file() => fs::read(&path)?,
            Ok(_) => return Err(crate::Error::Invalid("record is not a plain file")),
            Err(e) if e.kind() == ErrorKind::NotFound => Vec::new(),
            Err(e) => return Err(e.into()),
        };
        let done = bytes.split(|b| *b == b'\n').filter_map(decode).collect();
        Ok(Self {
            root: root.into(),
            path,
            file: None,
            done,
        })
    }

    /// Where this file was saved, if it is still there with the right size.
    pub fn find(&self, meta: &FileMeta) -> Option<PathBuf> {
        // The record is checked like a peer's path, since it could be damaged.
        let components = name::safe_components(self.done.get(&meta.file_index)?).ok()?;
        let mut path = self.root.clone();
        path.extend(components);
        let found = fs::symlink_metadata(&path).ok()?;
        (found.is_file() && found.len() == meta.layout.size()).then_some(path)
    }

    pub fn add(&mut self, file_index: u32, saved: &Path) -> Result<()> {
        let Ok(inside) = saved.strip_prefix(&self.root) else {
            return Err(crate::Error::Invalid("path"));
        };
        let parts: Option<Vec<&str>> = inside.iter().map(|part| part.to_str()).collect();
        let parts = parts.ok_or(crate::Error::Invalid("path"))?;
        let rest = format!("{file_index}\t{}", parts.join("/"));
        let file = match &mut self.file {
            Some(file) => file,
            None => {
                let file = OpenOptions::new()
                    .append(true)
                    .create(true)
                    .open(&self.path)?;
                self.file.insert(file)
            }
        };
        // The line break in front ends a line that a crash cut off.
        Ok(file.write_all(format!("\n{}\t{rest}\n", checksum(&rest)).as_bytes())?)
    }

    /// Deletes the record, once the whole transfer is complete.
    pub fn clear(&mut self) -> Result<()> {
        self.file = None;
        match fs::remove_file(&self.path) {
            Err(e) if e.kind() != ErrorKind::NotFound => Err(e.into()),
            _ => Ok(()),
        }
    }
}

/// The part of the record's name that identifies the peer and transfer.
pub(crate) fn record_id(peer: &[u8; 32], transfer_id: &[u8; 16]) -> String {
    let mut hasher = blake3::Hasher::new();
    hasher.update(peer);
    hasher.update(transfer_id);
    hasher.finalize().to_hex()[..32].to_owned()
}

fn checksum(rest: &str) -> String {
    blake3::hash(rest.as_bytes()).to_hex()[..16].to_owned()
}

fn decode(line: &[u8]) -> Option<(u32, String)> {
    let (sum, rest) = std::str::from_utf8(line).ok()?.split_once('\t')?;
    if checksum(rest) != sum {
        return None;
    }
    let (index, path) = rest.split_once('\t')?;
    Some((index.parse().ok()?, path.to_owned()))
}
