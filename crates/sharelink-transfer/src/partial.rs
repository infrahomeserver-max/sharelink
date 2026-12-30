//! A file being received. It survives interruption and crashes.

use crate::journal::Journal;
use crate::{Error, Hash, Layout, Result, name};
use std::fs::{self, File, OpenOptions};
use std::io::{ErrorKind, Read, Seek, SeekFrom, Write};
use std::ops::Range;
use std::path::{Path, PathBuf};

/// What identifies an incoming file.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileMeta {
    pub peer: [u8; 32],
    pub transfer_id: [u8; 16],
    pub file_index: u32,
    pub path: String,
    pub modified_ms: i64,
    pub layout: Layout,
}

const JOURNAL_MAGIC: &[u8; 4] = b"SLJ1";

/// Bytes at the start of a journal that hold the peer and transfer ID.
pub(crate) const JOURNAL_IDS_LEN: usize = 4 + 32 + 16;

/// The peer and transfer ID from the start of a journal, if it is one.
pub(crate) fn journal_ids(start: &[u8]) -> Option<([u8; 32], [u8; 16])> {
    let rest = start.strip_prefix(JOURNAL_MAGIC)?;
    let peer = rest.get(..32)?.try_into().ok()?;
    let transfer = rest.get(32..48)?.try_into().ok()?;
    Some((peer, transfer))
}

impl FileMeta {
    fn header(&self) -> Vec<u8> {
        let mut h = JOURNAL_MAGIC.to_vec();
        h.extend_from_slice(&self.peer);
        h.extend_from_slice(&self.transfer_id);
        h.extend_from_slice(&self.file_index.to_le_bytes());
        h.extend_from_slice(&self.modified_ms.to_le_bytes());
        h.extend_from_slice(&self.layout.size().to_le_bytes());
        h.extend_from_slice(&self.layout.chunk_size().to_le_bytes());
        h.extend_from_slice(&(self.path.len() as u32).to_le_bytes());
        h.extend_from_slice(self.path.as_bytes());
        h
    }

    /// The peer is part of the name, so one peer cannot disturb another's files.
    fn temp_name(&self) -> String {
        let mut hasher = blake3::Hasher::new();
        hasher.update(&self.peer);
        hasher.update(&self.transfer_id);
        hasher.update(&self.file_index.to_le_bytes());
        format!("{}{}", name::TEMP_PREFIX, &hasher.finalize().to_hex()[..32])
    }
}

pub struct PartialFile {
    layout: Layout,
    file: File,
    journal: Journal,
    hashes: Vec<Option<Hash>>,
    dir: PathBuf,
    name: String,
    part_path: PathBuf,
    journal_path: PathBuf,
}

/// Bytes still needed on the disk for these files, less what is stored already.
fn space_needed(root: &Path, files: &[FileMeta]) -> u64 {
    let stored = |meta: &FileMeta| {
        let mut path = root.to_path_buf();
        path.extend(name::safe_components(&meta.path).ok()?);
        path.set_file_name(format!("{}.part", meta.temp_name()));
        Some(fs::symlink_metadata(path).ok()?.len())
    };
    files.iter().fold(0, |sum: u64, meta| {
        let left = meta.layout.size().saturating_sub(stored(meta).unwrap_or(0));
        sum.saturating_add(left)
    })
}

/// Bytes that can still be written where this folder is. `None` if the system
/// cannot say.
pub fn free_space(folder: &Path) -> Option<u64> {
    fs4::available_space(folder).ok()
}

/// Fails if the disk has too little free space for these files. Passes if the
/// system cannot say, since writing then reports a full disk.
pub fn check_space(root: &Path, files: &[FileMeta]) -> Result<()> {
    match free_space(root) {
        Some(free) if free < space_needed(root, files) => Err(std::io::Error::new(
            ErrorKind::StorageFull,
            "there is not enough free space for these files",
        )
        .into()),
        _ => Ok(()),
    }
}

impl PartialFile {
    /// Starts receiving a file, or continues where an earlier attempt stopped.
    pub fn open(root: &Path, meta: &FileMeta) -> Result<Self> {
        let components = name::safe_components(&meta.path)?;
        let dir = name::prepare_parent(root, &components)?;
        let name = components.last().cloned().ok_or(Error::Invalid("path"))?;
        let temp = meta.temp_name();
        let part_path = dir.join(format!("{temp}.part"));
        let journal_path = dir.join(format!("{temp}.journal"));

        let loaded = Journal::open(&journal_path, &meta.header())?;
        let file = open_part(&part_path)?;
        let count =
            usize::try_from(meta.layout.chunk_count()).map_err(|_| Error::Invalid("file size"))?;

        let mut this = Self {
            layout: meta.layout,
            file,
            journal: loaded.journal,
            hashes: vec![None; count],
            dir,
            name,
            part_path,
            journal_path,
        };
        this.restore(&loaded.records, loaded.clean)?;
        Ok(this)
    }

    fn restore(&mut self, records: &[(u64, Hash)], clean: bool) -> Result<()> {
        for (index, hash) in records {
            if let Some(slot) = self.hashes.get_mut(*index as usize) {
                *slot = Some(*hash);
            }
        }
        let on_disk = self.file.metadata()?.len();
        let mut buf = Vec::new();
        for i in 0..self.hashes.len() {
            let Some(hash) = self.hashes[i] else { continue };
            let index = i as u64;
            let len = self.layout.chunk_len(index).unwrap_or(0);
            let offset = self.layout.offset(index);
            if offset + u64::from(len) > on_disk {
                self.hashes[i] = None;
            } else if !clean {
                // After a crash the journal may be ahead of the data.
                buf.resize(len as usize, 0);
                self.file.seek(SeekFrom::Start(offset))?;
                self.file.read_exact(&mut buf)?;
                if self.layout.hash_chunk(index, &buf) != hash {
                    self.hashes[i] = None;
                }
            }
        }
        Ok(())
    }

    /// Checks a chunk and stores it. A chunk we already have is ignored.
    pub fn write_chunk(&mut self, index: u64, hash: &Hash, data: &[u8]) -> Result<()> {
        let expected = self
            .layout
            .chunk_len(index)
            .ok_or(Error::Invalid("chunk index"))?;
        if data.len() != expected as usize {
            return Err(Error::Invalid("chunk length"));
        }
        if self.layout.hash_chunk(index, data) != *hash {
            return Err(Error::HashMismatch);
        }
        if self.hashes[index as usize].is_some() {
            return Ok(());
        }
        self.file.seek(SeekFrom::Start(self.layout.offset(index)))?;
        self.file.write_all(data)?;
        self.journal.append(index, hash)?;
        self.hashes[index as usize] = Some(*hash);
        Ok(())
    }

    /// The chunks still needed, as ranges without their end.
    pub fn missing(&self) -> Vec<Range<u64>> {
        let mut out: Vec<Range<u64>> = Vec::new();
        for (i, hash) in self.hashes.iter().enumerate() {
            if hash.is_some() {
                continue;
            }
            let i = i as u64;
            match out.last_mut() {
                Some(last) if last.end == i => last.end = i + 1,
                _ => out.push(i..i + 1),
            }
        }
        out
    }

    /// Stops for now. The next `open` continues without checking every chunk.
    pub fn suspend(mut self) -> Result<()> {
        self.file.sync_all()?;
        self.journal.mark_clean()
    }

    /// Checks the whole file and moves it into place. Returns its final path.
    ///
    /// On a mismatch the partial data is deleted, since it cannot be known
    /// which chunk came from a different version of the file.
    pub fn finish(self, expected: &Hash) -> Result<PathBuf> {
        self.check(expected)?.save()
    }

    /// The first half of `finish`: checks the whole file, which is quick. The
    /// file is not in place, and may not be on the disk, until it is saved.
    pub fn check(self, expected: &Hash) -> Result<CheckedFile> {
        let hashes: Option<Vec<Hash>> = self.hashes.iter().copied().collect();
        let hashes = hashes.ok_or(Error::Invalid("file ended with chunks missing"))?;
        if self.layout.file_hash(&hashes)? != *expected {
            self.discard()?;
            return Err(Error::HashMismatch);
        }
        Ok(CheckedFile(self))
    }

    /// Deletes the partial data.
    pub fn discard(self) -> Result<()> {
        drop(self.file);
        drop(self.journal);
        fs::remove_file(&self.part_path)?;
        Ok(fs::remove_file(&self.journal_path)?)
    }
}

/// A complete file with the right hash, still under its temporary name.
/// Dropping it leaves the same state as a crash, so it can be resumed.
pub struct CheckedFile(PartialFile);

impl CheckedFile {
    pub fn size(&self) -> u64 {
        self.0.layout.size()
    }

    /// Flushes the file to disk, then moves it into place. Returns its final
    /// path. The flush can take long.
    pub fn save(self) -> Result<PathBuf> {
        let part = self.0;
        part.file.sync_all()?;
        drop(part.file);
        let dest = name::place(&part.part_path, &part.dir, &part.name)?;
        drop(part.journal);
        fs::remove_file(&part.journal_path)?;
        Ok(dest)
    }
}

/// Opens the data file without following a link placed at its name.
fn open_part(path: &Path) -> Result<File> {
    match fs::symlink_metadata(path) {
        Ok(m) if !m.is_file() => return Err(Error::Invalid("partial file is not a plain file")),
        Ok(_) => {}
        Err(e) if e.kind() == ErrorKind::NotFound => {
            return Ok(OpenOptions::new()
                .read(true)
                .write(true)
                .create_new(true)
                .open(path)?);
        }
        Err(e) => return Err(e.into()),
    }
    Ok(OpenOptions::new().read(true).write(true).open(path)?)
}
