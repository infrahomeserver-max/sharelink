//! Interruption, crash and damage tests for received files.
#![allow(clippy::single_range_in_vec_init)] // `missing` really returns ranges.

use sharelink_transfer::chunk::MIN_CHUNK;
use sharelink_transfer::{Error, FileMeta, Finished, Hash, Layout, PartialFile, check_space};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("sharelink-test-{}-{n}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        Self(dir)
    }

    fn find(&self, ext: &str) -> PathBuf {
        fs::read_dir(&self.0)
            .unwrap()
            .map(|e| e.unwrap().path())
            .find(|p| p.extension().is_some_and(|e| e == ext))
            .unwrap()
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct Source {
    data: Vec<u8>,
    meta: FileMeta,
}

impl Source {
    fn new(path: &str, size: usize) -> Self {
        let data: Vec<u8> = (0..size).map(|i| (i * 7 % 253) as u8).collect();
        let meta = FileMeta {
            peer: [1; 32],
            transfer_id: [2; 16],
            file_index: 0,
            path: path.into(),
            modified_ms: 1234,
            layout: Layout::for_size(size as u64),
        };
        Self { data, meta }
    }

    fn chunk(&self, index: u64) -> (Hash, &[u8]) {
        let start = self.meta.layout.offset(index) as usize;
        let len = self.meta.layout.chunk_len(index).unwrap() as usize;
        let data = &self.data[start..start + len];
        (self.meta.layout.hash_chunk(index, data), data)
    }

    fn send(&self, to: &mut PartialFile, index: u64) {
        let (hash, data) = self.chunk(index);
        to.write_chunk(index, &hash, data).unwrap();
    }

    fn send_missing(&self, to: &mut PartialFile) -> u64 {
        let wanted: Vec<u64> = to.missing().into_iter().flatten().collect();
        for index in &wanted {
            self.send(to, *index);
        }
        wanted.len() as u64
    }

    fn hash(&self) -> Hash {
        *blake3::hash(&self.data).as_bytes()
    }

    fn open(&self, dir: &Path) -> PartialFile {
        PartialFile::open(dir, &self.meta).unwrap()
    }
}

const MIB: usize = MIN_CHUNK as usize;

#[test]
fn files_of_many_sizes_arrive_intact() {
    for size in [0, 1, MIB, MIB + 1, 3 * MIB + 5] {
        let dir = TempDir::new();
        let src = Source::new("sub/folder/file.bin", size);
        let mut part = src.open(&dir.0);
        src.send_missing(&mut part);
        let dest = part.finish(&src.hash()).unwrap();
        assert_eq!(dest, dir.0.join("sub/folder/file.bin"));
        assert_eq!(fs::read(&dest).unwrap(), src.data);
        let left = fs::read_dir(dest.parent().unwrap()).unwrap().count();
        assert_eq!(left, 1, "temporary files are removed");
    }
}

#[test]
fn clean_stop_resends_nothing_already_received() {
    let dir = TempDir::new();
    let src = Source::new("a", 5 * MIB);
    let mut part = src.open(&dir.0);
    src.send(&mut part, 0);
    src.send(&mut part, 3);
    part.suspend().unwrap();

    let mut part = src.open(&dir.0);
    assert_eq!(part.missing(), [1..3, 4..5]);
    assert_eq!(src.send_missing(&mut part), 3);
    let dest = part.finish(&src.hash()).unwrap();
    assert_eq!(fs::read(dest).unwrap(), src.data);
}

#[test]
fn crash_with_lost_data_requests_it_again() {
    let dir = TempDir::new();
    let src = Source::new("a", 4 * MIB);
    let mut part = src.open(&dir.0);
    for i in 0..3 {
        src.send(&mut part, i);
    }
    drop(part); // No clean marker, as after a crash.

    // Chunk 1 was recorded, but its data never reached the disk.
    let path = dir.find("part");
    let mut bytes = fs::read(&path).unwrap();
    bytes[MIB..2 * MIB].fill(0);
    fs::write(&path, bytes).unwrap();

    let mut part = src.open(&dir.0);
    assert_eq!(part.missing(), [1..2, 3..4]);
    src.send_missing(&mut part);
    part.finish(&src.hash()).unwrap();
}

#[test]
fn a_crash_after_an_earlier_clean_stop_is_still_checked() {
    let dir = TempDir::new();
    let src = Source::new("a", 3 * MIB);
    let mut part = src.open(&dir.0);
    src.send(&mut part, 0);
    part.suspend().unwrap();
    let mut part = src.open(&dir.0);
    src.send(&mut part, 1);
    drop(part);

    let path = dir.find("part");
    let mut bytes = fs::read(&path).unwrap();
    bytes[MIB] ^= 1;
    fs::write(&path, bytes).unwrap();
    assert_eq!(src.open(&dir.0).missing(), [1..3]);
}

#[test]
fn journal_cut_at_any_byte_recovers() {
    let src = Source::new("a", 3 * MIB);
    let dir = TempDir::new();
    let mut part = src.open(&dir.0);
    src.send(&mut part, 0);
    src.send(&mut part, 1);
    drop(part);
    let path = dir.find("journal");
    let full = fs::read(&path).unwrap();

    for len in (0..full.len()).rev() {
        fs::write(&path, &full[..len]).unwrap();
        let part = src.open(&dir.0);
        let missing: u64 = part.missing().iter().map(|r| r.end - r.start).sum();
        let records = len.saturating_sub(full.len() - 88) / 44;
        assert_eq!(missing, 3 - records as u64, "journal cut to {len} bytes");
    }

    let mut part = src.open(&dir.0);
    src.send_missing(&mut part);
    part.finish(&src.hash()).unwrap();
}

#[test]
fn missing_part_file_starts_again() {
    let dir = TempDir::new();
    let src = Source::new("a", 2 * MIB);
    let mut part = src.open(&dir.0);
    src.send(&mut part, 0);
    part.suspend().unwrap();
    fs::remove_file(dir.find("part")).unwrap();
    assert_eq!(src.open(&dir.0).missing(), [0..2]);
}

#[test]
fn bad_chunks_are_refused_and_can_be_sent_again() {
    let dir = TempDir::new();
    let src = Source::new("a", 2 * MIB);
    let mut part = src.open(&dir.0);
    let (hash, data) = src.chunk(0);
    let mut damaged = data.to_vec();
    damaged[10] ^= 1;
    assert!(matches!(
        part.write_chunk(0, &hash, &damaged),
        Err(Error::HashMismatch)
    ));
    assert!(part.write_chunk(0, &hash, &data[1..]).is_err());
    assert!(part.write_chunk(2, &hash, data).is_err());
    assert!(part.write_chunk(1, &hash, data).is_err(), "wrong position");
    assert_eq!(part.missing(), [0..2]);
    src.send_missing(&mut part);
    part.finish(&src.hash()).unwrap();
}

#[test]
fn wrong_final_hash_leaves_nothing_behind() {
    let dir = TempDir::new();
    let src = Source::new("a", 2 * MIB);
    let mut part = src.open(&dir.0);
    src.send_missing(&mut part);
    assert!(matches!(part.finish(&[0; 32]), Err(Error::HashMismatch)));
    assert_eq!(fs::read_dir(&dir.0).unwrap().count(), 0);
}

#[test]
fn existing_files_are_never_overwritten() {
    let dir = TempDir::new();
    fs::write(dir.0.join("a.txt"), "mine").unwrap();
    let src = Source::new("a.txt", 10);
    let mut part = src.open(&dir.0);
    src.send_missing(&mut part);
    let dest = part.finish(&src.hash()).unwrap();
    assert_eq!(dest, dir.0.join("a (1).txt"));
    assert_eq!(fs::read(dir.0.join("a.txt")).unwrap(), b"mine");
}

#[test]
fn the_same_file_cannot_be_received_twice_at_once() {
    let dir = TempDir::new();
    let src = Source::new("a", 10);
    let first = src.open(&dir.0);
    assert!(matches!(
        PartialFile::open(&dir.0, &src.meta),
        Err(Error::Busy)
    ));
    drop(first);
    src.open(&dir.0);
}

#[cfg(unix)]
#[test]
fn links_are_not_followed() {
    let dir = TempDir::new();
    let outside = TempDir::new();
    std::os::unix::fs::symlink(&outside.0, dir.0.join("link")).unwrap();
    let src = Source::new("link/a", 10);
    assert!(PartialFile::open(&dir.0, &src.meta).is_err());
    assert_eq!(fs::read_dir(&outside.0).unwrap().count(), 0);

    // A link where the data file should be.
    let src = Source::new("b", 10);
    drop(src.open(&dir.0));
    let part = dir.find("part");
    fs::remove_file(&part).unwrap();
    let target = outside.0.join("target");
    fs::write(&target, "").unwrap();
    std::os::unix::fs::symlink(&target, &part).unwrap();
    assert!(PartialFile::open(&dir.0, &src.meta).is_err());
}

#[test]
fn finished_files_are_remembered_unless_the_record_is_damaged() {
    let dir = TempDir::new();
    let load = || Finished::load(&dir.0, &[1; 32], &[2; 16]).unwrap();
    let meta = Source::new("a", 3).meta;
    fs::create_dir(dir.0.join("sub")).unwrap();
    let saved = dir.0.join("sub").join("a (1)");
    fs::write(&saved, "abc").unwrap();
    load().add(0, &saved).unwrap();
    assert_eq!(load().find(&meta), Some(saved.clone()));

    // The format from docs/SPEC.md, written by hand.
    let line = |rest: &str| format!("{}\t{rest}", &blake3::hash(rest.as_bytes()).to_hex()[..16]);
    let record = dir.find("done");
    fs::write(&record, line("0\tsub/a (1)")).unwrap();
    assert_eq!(load().find(&meta), Some(saved.clone()));

    let good = line("0\tsub/a (1)");
    let outside = dir.0.with_extension("outside");
    fs::write(&outside, "abc").unwrap();
    let escape = format!("0\t../{}", outside.file_name().unwrap().to_str().unwrap());
    for bad in [
        &good[..good.len() - 1],
        &good[1..],
        "",
        "\t",
        &line(&escape),
    ] {
        fs::write(&record, bad).unwrap();
        assert_eq!(load().find(&meta), None, "{bad:?}");
    }
    fs::remove_file(outside).unwrap();

    // A line that a crash cut off does not damage the next one.
    fs::write(&record, &good[..9]).unwrap();
    load().add(0, &saved).unwrap();
    assert_eq!(load().find(&meta), Some(saved.clone()));

    // A file the user changed or removed is received again.
    fs::write(&saved, "abcd").unwrap();
    assert_eq!(load().find(&meta), None);
    load().clear().unwrap();
    assert!(!record.exists());
}

#[test]
fn a_transfer_larger_than_the_disk_is_refused() {
    let dir = TempDir::new();
    let mut meta = Source::new("sub/a", 10).meta;
    check_space(&dir.0, std::slice::from_ref(&meta)).unwrap();
    // The largest file allowed, 16 TiB, many times over.
    meta.layout = Layout::from_peer(1 << 44, 4 << 20).unwrap();
    let result = check_space(&dir.0, &vec![meta; 1000]);
    assert!(matches!(result, Err(Error::Io(e)) if e.kind() == std::io::ErrorKind::StorageFull));
    assert_eq!(fs::read_dir(&dir.0).unwrap().count(), 0);
}

/// Small repeatable random numbers (xorshift), so that a failure can be repeated.
fn random(state: &mut u64) -> usize {
    *state ^= *state << 13;
    *state ^= *state >> 7;
    *state ^= *state << 17;
    (*state >> 16) as usize
}

#[test]
fn a_journal_damaged_at_random_never_gives_a_wrong_file() {
    let src = Source::new("a", 3 * MIB + 5);
    let mut state = 0x5eed;
    for round in 0..150 {
        let dir = TempDir::new();
        let mut part = src.open(&dir.0);
        src.send(&mut part, 0);
        src.send(&mut part, 2);
        if round % 2 == 0 {
            part.suspend().unwrap();
        } else {
            drop(part);
        }
        let path = dir.find("journal");
        let mut bytes = fs::read(&path).unwrap();
        for _ in 0..1 + random(&mut state) % 4 {
            let at = random(&mut state) % bytes.len();
            match random(&mut state) % 3 {
                0 => bytes[at] ^= 1 << (random(&mut state) % 8),
                1 => bytes.insert(at, random(&mut state) as u8),
                _ => drop(bytes.remove(at)),
            }
        }
        fs::write(&path, bytes).unwrap();

        let mut part = src.open(&dir.0);
        src.send_missing(&mut part);
        let dest = part.finish(&src.hash()).unwrap();
        assert!(fs::read(dest).unwrap() == src.data, "round {round}");
    }
}

#[test]
fn random_paths_never_leave_the_folder() {
    let parts = [
        "..", ".", "/", "\\", "a", "CON", ":", "\0", " ", "\u{202e}", "é", "~", "C:", "\n", "%2e",
    ];
    let mut state = 0x5eed;
    for _ in 0..100_000 {
        let count = 1 + random(&mut state) % 8;
        let path: String = (0..count)
            .map(|_| parts[random(&mut state) % parts.len()])
            .collect();
        let Ok(components) = sharelink_transfer::name::safe_components(&path) else {
            continue;
        };
        for c in &components {
            // Exactly one ordinary name, as the platform itself sees it.
            let mut seen = Path::new(c).components();
            assert!(
                matches!(seen.next(), Some(std::path::Component::Normal(n)) if n == c.as_str()),
                "{path:?}"
            );
            assert!(seen.next().is_none(), "{path:?}");
        }
    }
}
