//! Removal of what old unfinished transfers left in the receive folder.

use sharelink_transfer::cleanup::{KEEP, Removed, find_old};
use sharelink_transfer::{FileMeta, Finished, Layout, PartialFile};
use std::fs::{self, File};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, SystemTime};

const DAY: Duration = Duration::from_secs(24 * 3600);

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let name = format!("sharelink-cleanup-{}-{n}", std::process::id());
        let dir = std::env::temp_dir().join(name);
        fs::create_dir(&dir).unwrap();
        Self(dir)
    }

    /// Our own files anywhere below the folder, sorted.
    fn ours(&self) -> Vec<PathBuf> {
        let mut out = Vec::new();
        let mut dirs = vec![self.0.clone()];
        while let Some(dir) = dirs.pop() {
            for entry in fs::read_dir(dir).unwrap() {
                let entry = entry.unwrap();
                if entry.file_type().unwrap().is_dir() {
                    dirs.push(entry.path());
                } else if entry
                    .file_name()
                    .to_string_lossy()
                    .starts_with(".sharelink-")
                {
                    out.push(entry.path());
                }
            }
        }
        out.sort();
        out
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn meta(path: &str, transfer: u8, size: u64) -> FileMeta {
    FileMeta {
        peer: [1; 32],
        transfer_id: [transfer; 16],
        file_index: 0,
        path: path.into(),
        modified_ms: 1234,
        layout: Layout::for_size(size),
    }
}

/// Leaves a partly received file behind, as an interrupted transfer would.
fn leave_partial(root: &Path, meta: &FileMeta) {
    let mut file = PartialFile::open(root, meta).unwrap();
    let data = vec![7; meta.layout.chunk_len(0).unwrap() as usize];
    let hash = meta.layout.hash_chunk(0, &data);
    file.write_chunk(0, &hash, &data).unwrap();
    file.suspend().unwrap();
}

/// Sets the modified time of every one of our files below `root`.
fn age_all(dir: &TempDir, days: u32) {
    for path in dir.ours() {
        age(&path, days);
    }
}

fn age(path: &Path, days: u32) {
    let file = File::options().write(true).open(path).unwrap();
    file.set_modified(SystemTime::now() - DAY * days).unwrap();
}

#[test]
fn keeps_unfinished_files_for_seven_days() {
    assert_eq!(KEEP, DAY * 7);
}

#[test]
fn old_partial_files_are_removed_with_their_journal() {
    let dir = TempDir::new();
    fs::create_dir(dir.0.join("photos")).unwrap();
    fs::write(dir.0.join("photos/mine.jpg"), b"user data").unwrap();
    leave_partial(&dir.0, &meta("photos/a.jpg", 2, 3 << 20));
    age_all(&dir, 8);
    assert_eq!(dir.ours().len(), 2);

    let old = find_old(&dir.0, KEEP);
    assert_eq!(old.files(), 1);
    assert!(old.bytes() >= 1 << 20);
    let bytes = old.bytes();
    assert_eq!(old.remove(), Removed { files: 1, bytes });

    assert!(dir.ours().is_empty());
    assert_eq!(
        fs::read(dir.0.join("photos/mine.jpg")).unwrap(),
        b"user data"
    );
}

#[test]
fn recent_partial_files_are_kept() {
    let dir = TempDir::new();
    leave_partial(&dir.0, &meta("a.bin", 2, 100));
    age_all(&dir, 6);
    assert!(find_old(&dir.0, KEEP).is_empty());
    assert_eq!(dir.ours().len(), 2);
}

#[test]
fn age_counts_from_the_newest_file_of_a_pair() {
    let dir = TempDir::new();
    leave_partial(&dir.0, &meta("a.bin", 2, 100));
    for path in dir.ours() {
        let recent = path.extension().is_some_and(|e| e == "journal");
        age(&path, if recent { 1 } else { 30 });
    }
    assert!(find_old(&dir.0, KEEP).is_empty());
}

#[test]
fn a_file_being_received_is_never_removed() {
    let dir = TempDir::new();
    let meta = meta("a.bin", 2, 100);
    leave_partial(&dir.0, &meta);
    let open = PartialFile::open(&dir.0, &meta).unwrap();
    age_all(&dir, 30);

    // Found while open, but still locked when removing.
    let old = find_old(&dir.0, KEEP);
    assert_eq!(old.remove(), Removed { files: 0, bytes: 0 });
    assert_eq!(dir.ours().len(), 2);
    drop(open);
}

#[test]
fn a_file_dated_in_the_future_is_kept() {
    let dir = TempDir::new();
    leave_partial(&dir.0, &meta("a.bin", 2, 100));
    for path in dir.ours() {
        let file = File::options().write(true).open(&path).unwrap();
        file.set_modified(SystemTime::now() + DAY * 30).unwrap();
    }
    assert!(find_old(&dir.0, KEEP).is_empty());
}

#[test]
fn old_record_of_finished_files_is_removed() {
    let dir = TempDir::new();
    fs::write(dir.0.join("done.txt"), b"x").unwrap();
    let mut finished = Finished::load(&dir.0, &[1; 32], &[2; 16]).unwrap();
    finished.add(0, &dir.0.join("done.txt")).unwrap();
    drop(finished);
    age_all(&dir, 8);

    let old = find_old(&dir.0, KEEP);
    assert_eq!(old.files(), 0);
    assert!(!old.is_empty());
    old.remove();
    assert!(dir.ours().is_empty());
    assert!(dir.0.join("done.txt").exists());
}

#[test]
fn record_of_finished_files_stays_while_its_transfer_is_recent() {
    let dir = TempDir::new();
    fs::write(dir.0.join("done.txt"), b"x").unwrap();
    let mut finished = Finished::load(&dir.0, &[1; 32], &[2; 16]).unwrap();
    finished.add(0, &dir.0.join("done.txt")).unwrap();
    drop(finished);
    // Another file of the same transfer, still arriving.
    let mut big = meta("sub/big.bin", 2, 100);
    big.file_index = 1;
    leave_partial(&dir.0, &big);
    // And an old one of another transfer.
    leave_partial(&dir.0, &meta("other.bin", 9, 100));
    for path in dir.ours() {
        let in_sub = path.parent() != Some(dir.0.as_path());
        age(&path, if in_sub { 1 } else { 30 });
    }

    let old = find_old(&dir.0, KEEP);
    assert_eq!(old.files(), 1);
    old.remove();
    let left: Vec<String> = dir
        .ours()
        .iter()
        .map(|p| p.extension().unwrap().to_string_lossy().into_owned())
        .collect();
    assert_eq!(left, ["done", "journal", "part"]);
}

#[test]
fn files_that_only_look_like_ours_are_left_alone() {
    let dir = TempDir::new();
    let names = [
        "notes.part",
        ".sharelink-short.part",
        ".sharelink-0123456789ABCDEF0123456789ABCDEF.part",
        ".sharelink-0123456789abcdef0123456789abcdef.txt",
        ".sharelink-0123456789abcdef0123456789abcdef0.part",
    ];
    for name in names {
        fs::write(dir.0.join(name), b"user data").unwrap();
        age(&dir.0.join(name), 30);
    }
    assert!(find_old(&dir.0, KEEP).is_empty());
}

#[cfg(unix)]
#[test]
fn links_to_other_folders_are_not_followed() {
    let outside = TempDir::new();
    leave_partial(&outside.0, &meta("a.bin", 2, 100));
    age_all(&outside, 30);
    let dir = TempDir::new();
    std::os::unix::fs::symlink(&outside.0, dir.0.join("link")).unwrap();

    assert!(find_old(&dir.0, KEEP).is_empty());
    assert_eq!(outside.ours().len(), 2);
}

#[test]
fn a_missing_folder_has_nothing_to_remove() {
    let dir = TempDir::new();
    assert!(find_old(&dir.0.join("gone"), KEEP).is_empty());
}
