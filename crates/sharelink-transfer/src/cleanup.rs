//! Removes what unfinished transfers left in the receive folder, once they are
//! old. See `docs/SPEC.md`, section 7.6.
//!
//! Only our own names are touched: the prefix, 32 lowercase hex digits and
//! `.part`, `.journal` or `.done`. A peer cannot create such names, since
//! received names with our prefix are renamed. Links are never followed.

use crate::finished::record_id;
use crate::name::TEMP_PREFIX;
use crate::partial::{JOURNAL_IDS_LEN, journal_ids};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{ErrorKind, Read};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

/// How long unfinished transfers are kept.
pub const KEEP: Duration = Duration::from_secs(7 * 24 * 3600);

const ID_LEN: usize = 32;

/// What `Leftovers::remove` freed.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Removed {
    /// Partly received files.
    pub files: usize,
    pub bytes: u64,
}

/// The data and journal of one partly received file.
#[derive(Debug, Default)]
struct Pair {
    part: Option<PathBuf>,
    journal: Option<PathBuf>,
    newest: Option<SystemTime>,
    bytes: u64,
}

/// Old leftovers found in a receive folder.
#[derive(Debug, Default)]
pub struct Leftovers {
    pairs: Vec<Pair>,
    /// Records of finished files, with their size.
    records: Vec<(PathBuf, u64)>,
}

#[derive(PartialEq)]
enum Kind {
    Part,
    Journal,
    Record,
}

/// Finds leftovers in `root` and its subfolders that have not changed for
/// longer than `keep`. Folders that cannot be read are skipped.
pub fn find_old(root: &Path, keep: Duration) -> Leftovers {
    let now = SystemTime::now();
    // A time in the future counts as new.
    let is_old = |time: SystemTime| now.duration_since(time).is_ok_and(|age| age > keep);

    let mut pairs: HashMap<(PathBuf, String), Pair> = HashMap::new();
    let mut records = Vec::new();
    let mut dirs = vec![root.to_path_buf()];
    while let Some(dir) = dirs.pop() {
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        for entry in entries.flatten() {
            // Does not follow links, so nothing outside `root` is reached.
            let Ok(file_type) = entry.file_type() else {
                continue;
            };
            if file_type.is_dir() {
                dirs.push(entry.path());
                continue;
            }
            if !file_type.is_file() {
                continue;
            }
            let Some((id, kind)) = parse(&entry.file_name()) else {
                continue;
            };
            let Ok(meta) = entry.metadata() else { continue };
            let modified = meta.modified().unwrap_or(now);
            if kind == Kind::Record {
                // Records are kept only in the receive folder itself.
                if dir == root {
                    records.push((entry.path(), id, modified, meta.len()));
                }
                continue;
            }
            let pair = pairs.entry((dir.clone(), id)).or_default();
            pair.newest = pair.newest.max(Some(modified));
            pair.bytes = pair.bytes.saturating_add(meta.len());
            match kind {
                Kind::Part => pair.part = Some(entry.path()),
                _ => pair.journal = Some(entry.path()),
            }
        }
    }

    let mut out = Leftovers::default();
    // Records of transfers that still have a recent file are kept.
    let mut in_use = HashSet::new();
    for pair in pairs.into_values() {
        if pair.newest.is_some_and(is_old) {
            out.pairs.push(pair);
        } else if let Some(id) = pair.journal.as_deref().and_then(journal_record_id) {
            in_use.insert(id);
        }
    }
    for (path, id, modified, bytes) in records {
        if is_old(modified) && !in_use.contains(&id) {
            out.records.push((path, bytes));
        }
    }
    out
}

impl Leftovers {
    pub fn is_empty(&self) -> bool {
        self.pairs.is_empty() && self.records.is_empty()
    }

    /// Partly received files.
    pub fn files(&self) -> usize {
        self.pairs.len()
    }

    pub fn bytes(&self) -> u64 {
        let pairs = self.pairs.iter().map(|p| p.bytes);
        let records = self.records.iter().map(|r| r.1);
        pairs.chain(records).fold(0, u64::saturating_add)
    }

    /// Deletes the leftovers. A file that is being received again is skipped,
    /// and so is anything that cannot be deleted.
    pub fn remove(self) -> Removed {
        let mut removed = Removed::default();
        for pair in self.pairs {
            // Holding the journal's lock keeps a transfer from resuming meanwhile.
            let _lock = match &pair.journal {
                Some(journal) => match lock(journal) {
                    Some(file) => Some(file),
                    None => continue,
                },
                None => None,
            };
            // The data goes first, as the journal is what makes it trusted.
            let part_gone = pair.part.as_deref().is_none_or(delete);
            let journal_gone = pair.journal.as_deref().is_none_or(delete);
            if part_gone && journal_gone {
                removed.files += 1;
                removed.bytes = removed.bytes.saturating_add(pair.bytes);
            }
        }
        for (path, bytes) in self.records {
            if delete(&path) {
                removed.bytes = removed.bytes.saturating_add(bytes);
            }
        }
        removed
    }
}

/// Recognizes our own file names. Returns the ID and the kind.
fn parse(name: &std::ffi::OsStr) -> Option<(String, Kind)> {
    let rest = name.to_str()?.strip_prefix(TEMP_PREFIX)?;
    let (id, ext) = rest.split_once('.')?;
    let kind = match ext {
        "part" => Kind::Part,
        "journal" => Kind::Journal,
        "done" => Kind::Record,
        _ => return None,
    };
    let hex = |c: char| c.is_ascii_digit() || ('a'..='f').contains(&c);
    (id.len() == ID_LEN && id.chars().all(hex)).then(|| (id.to_owned(), kind))
}

/// The ID of the record of finished files that belongs with a journal.
fn journal_record_id(journal: &Path) -> Option<String> {
    let mut start = [0; JOURNAL_IDS_LEN];
    File::open(journal).ok()?.read_exact(&mut start).ok()?;
    let (peer, transfer) = journal_ids(&start)?;
    Some(record_id(&peer, &transfer))
}

/// Locks a journal, unless a transfer is using it or it is gone.
fn lock(journal: &Path) -> Option<File> {
    let file = File::open(journal).ok()?;
    file.try_lock().ok()?;
    Some(file)
}

fn delete(path: &Path) -> bool {
    match fs::remove_file(path) {
        Ok(()) => true,
        Err(e) => e.kind() == ErrorKind::NotFound,
    }
}
