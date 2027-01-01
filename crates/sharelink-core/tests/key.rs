//! How the device key is kept. A lost key means pairing every device again, and
//! an exposed one lets others pose as this device.

use sharelink_core::{KeyError, Sealer, Settings, Store};
use sharelink_net::{PairedDevice, SecretKey};
use std::fs;
use std::io::{Error, Result};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("sharelink-key-{}-{n}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        Self(dir)
    }

    fn key_file(&self) -> PathBuf {
        self.0.join("device.key")
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

/// Stands in for the system's encryption, and can fail like it.
#[derive(Debug, Default)]
struct FakeSealer {
    cannot_seal: AtomicBool,
    cannot_open: AtomicBool,
    opens_wrongly: AtomicBool,
}

const TAG: &[u8] = b"sealed";

impl Sealer for FakeSealer {
    fn seal(&self, secret: &[u8]) -> Result<Vec<u8>> {
        if self.cannot_seal.load(Ordering::Relaxed) {
            return Err(Error::other("no key store"));
        }
        let hidden = secret.iter().map(|b| b ^ 0x5a);
        Ok(TAG.iter().copied().chain(hidden).collect())
    }

    fn open(&self, sealed: &[u8]) -> Result<Vec<u8>> {
        if self.cannot_open.load(Ordering::Relaxed) {
            return Err(Error::other("the key store lost its key"));
        }
        let hidden = sealed
            .strip_prefix(TAG)
            .ok_or_else(|| Error::other("changed"))?;
        let mask = if self.opens_wrongly.load(Ordering::Relaxed) {
            0
        } else {
            0x5a
        };
        Ok(hidden.iter().map(|b| b ^ mask).collect())
    }
}

fn sealed_store(dir: &TempDir) -> (Store, Arc<FakeSealer>) {
    let sealer = Arc::new(FakeSealer::default());
    let store = Store::open(&dir.0).unwrap().with_sealer(sealer.clone());
    (store, sealer)
}

/// A key as versions before sealing wrote it.
fn write_plain_key(path: &Path) -> SecretKey {
    let key = SecretKey::generate();
    fs::write(path, key.to_bytes()).unwrap();
    only_for_this_user(path);
    key
}

fn only_for_this_user(_path: &Path) {
    #[cfg(unix)]
    set_mode(_path, 0o600);
}

fn contains(dir: &TempDir, secret: &[u8]) -> bool {
    fs::read_dir(&dir.0).unwrap().any(|entry| {
        let data = fs::read(entry.unwrap().path()).unwrap();
        data.windows(secret.len()).any(|part| part == secret)
    })
}

fn is_unreadable(result: std::result::Result<SecretKey, KeyError>) -> bool {
    matches!(result, Err(KeyError::Unreadable(_)))
}

#[test]
fn a_sealed_key_is_kept_and_never_written_in_plain() {
    let dir = TempDir::new();
    let (store, _) = sealed_store(&dir);
    let key = store.key().unwrap();
    assert!(!contains(&dir, &key.to_bytes()));
    assert_eq!(fs::read(dir.key_file()).unwrap()[0], 1, "format version");
    assert_eq!(store.key().unwrap().to_bytes(), key.to_bytes());
}

#[test]
fn a_plain_key_is_sealed_and_removed() {
    let dir = TempDir::new();
    let (store, _) = sealed_store(&dir);
    let old = write_plain_key(&dir.key_file());
    assert!(contains(&dir, &old.to_bytes()));
    for _ in 0..2 {
        assert_eq!(store.key().unwrap().to_bytes(), old.to_bytes());
        assert!(!contains(&dir, &old.to_bytes()));
    }
}

#[test]
fn a_crash_while_sealing_loses_nothing() {
    for left_over in [&b""[..], b"half", &[1; 60]] {
        let dir = TempDir::new();
        let (store, _) = sealed_store(&dir);
        let old = write_plain_key(&dir.key_file());
        let temp = dir.0.join("device.key.tmp");
        fs::write(&temp, left_over).unwrap();
        assert_eq!(store.key().unwrap().to_bytes(), old.to_bytes());
        assert!(!temp.exists());
        assert!(!contains(&dir, &old.to_bytes()));
    }

    // A crash before the first key was in place.
    let dir = TempDir::new();
    let (store, _) = sealed_store(&dir);
    fs::write(dir.0.join("device.key.tmp"), "half").unwrap();
    let key = store.key().unwrap();
    assert_eq!(store.key().unwrap().to_bytes(), key.to_bytes());
}

#[test]
fn if_sealing_fails_the_plain_key_stays() {
    let dir = TempDir::new();
    let (store, sealer) = sealed_store(&dir);
    let old = write_plain_key(&dir.key_file());
    for fault in [&sealer.cannot_seal, &sealer.opens_wrongly] {
        fault.store(true, Ordering::Relaxed);
        let result = store.key();
        assert!(matches!(result, Err(KeyError::Io(_))), "{result:?}");
        assert_eq!(fs::read(dir.key_file()).unwrap(), old.to_bytes());
        fault.store(false, Ordering::Relaxed);
    }
    assert_eq!(store.key().unwrap().to_bytes(), old.to_bytes());

    // Without a key yet, none is written in plain either.
    let dir = TempDir::new();
    let (store, sealer) = sealed_store(&dir);
    sealer.cannot_seal.store(true, Ordering::Relaxed);
    assert!(store.key().is_err());
    assert!(!dir.key_file().exists());
}

#[test]
fn an_unreadable_key_is_never_replaced() {
    let dir = TempDir::new();
    let (store, sealer) = sealed_store(&dir);
    let key = store.key().unwrap();
    let good = fs::read(dir.key_file()).unwrap();

    sealer.cannot_open.store(true, Ordering::Relaxed);
    assert!(is_unreadable(store.key()));
    assert_eq!(fs::read(dir.key_file()).unwrap(), good);
    sealer.cannot_open.store(false, Ordering::Relaxed);
    assert_eq!(store.key().unwrap().to_bytes(), key.to_bytes());

    let mut changed = good.clone();
    changed[3] ^= 1;
    let mut newer = good.clone();
    newer[0] = 2;
    let too_long = vec![1; 1 << 20];
    for bad in [&good[..0], &good[..20], &changed, &newer, &too_long] {
        fs::write(dir.key_file(), bad).unwrap();
        assert!(is_unreadable(store.key()));
        assert_eq!(fs::read(dir.key_file()).unwrap(), bad);
    }
}

#[test]
fn starting_over_gives_a_new_identity_without_paired_devices() {
    let dir = TempDir::new();
    let (store, sealer) = sealed_store(&dir);
    let old = store.key().unwrap();
    let settings = Settings {
        name: "Desk".into(),
        folder: dir.0.join("in"),
        reduce_animations: false,
        lan_access: false,
        appearance: Default::default(),
        transfer_view: Default::default(),
    };
    store.save_settings(&settings).unwrap();
    let phone = PairedDevice {
        id: SecretKey::generate().public(),
        name: "phone".into(),
        key: None,
    };
    store.add(phone).unwrap();
    fs::write(dir.0.join("unsent"), "x").unwrap();
    sealer.cannot_open.store(true, Ordering::Relaxed);
    assert!(is_unreadable(store.key()));

    store.start_over().unwrap();
    sealer.cannot_open.store(false, Ordering::Relaxed);
    assert!(store.devices().unwrap().is_empty());
    assert!(!dir.0.join("unsent").exists());
    assert_eq!(store.settings().unwrap(), settings, "settings are kept");
    assert_ne!(store.key().unwrap().public(), old.public());
    // Also when there is nothing to remove.
    store.start_over().unwrap();
    store.start_over().unwrap();
}

#[test]
fn starting_twice_at_once_gives_one_key() {
    let dir = TempDir::new();
    let (store, _) = sealed_store(&dir);
    let ids: Vec<_> = std::thread::scope(|scope| {
        let load = || store.key().unwrap().public();
        let all: Vec<_> = (0..8).map(|_| scope.spawn(load)).collect();
        all.into_iter().map(|t| t.join().unwrap()).collect()
    });
    assert!(ids.iter().all(|id| *id == ids[0]));
}

#[cfg(unix)]
use unix::set_mode;

/// Linux and macOS, where the file permissions are the protection.
#[cfg(unix)]
mod unix {
    use super::*;
    use std::os::unix::fs::{PermissionsExt, symlink};

    pub fn set_mode(path: &Path, mode: u32) {
        fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
    }

    fn mode(path: &Path) -> u32 {
        fs::metadata(path).unwrap().permissions().mode() & 0o7777
    }

    #[test]
    fn the_key_and_its_folder_are_only_for_this_user() {
        let dir = TempDir::new();
        let folder = dir.0.join("new/sharelink");
        let store = Store::open(&folder).unwrap();
        let key = store.key().unwrap();
        assert_eq!(mode(&folder), 0o700);
        assert_eq!(mode(&folder.join("device.key")), 0o600);
        assert_eq!(fs::read(folder.join("device.key")).unwrap(), key.to_bytes());
        assert!(!folder.join("device.key.tmp").exists());
    }

    #[test]
    fn a_key_that_others_can_open_is_refused_on_every_load() {
        let dir = TempDir::new();
        let store = Store::open(&dir.0).unwrap();
        let key = store.key().unwrap();
        for bad in [0o640, 0o604, 0o644, 0o620, 0o602, 0o666] {
            set_mode(&dir.key_file(), bad);
            assert!(is_unreadable(store.key()), "{bad:o}");
            assert_eq!(mode(&dir.key_file()), bad, "not repaired silently");
            set_mode(&dir.key_file(), 0o600);
            assert_eq!(store.key().unwrap().to_bytes(), key.to_bytes());
        }
        set_mode(&dir.0, 0o755);
        assert!(is_unreadable(store.key()), "the folder counts too");
    }

    #[test]
    fn a_link_in_place_of_the_key_is_refused() {
        let dir = TempDir::new();
        let store = Store::open(&dir.0).unwrap();
        let elsewhere = dir.0.join("elsewhere");
        write_plain_key(&elsewhere);
        symlink(&elsewhere, dir.key_file()).unwrap();
        assert!(is_unreadable(store.key()));
    }

    #[test]
    fn a_folder_from_an_older_version_is_closed_to_others() {
        let dir = TempDir::new();
        let key = write_plain_key(&dir.key_file());
        set_mode(&dir.0, 0o775);
        let store = Store::open(&dir.0).unwrap();
        assert_eq!(mode(&dir.0), 0o700);
        assert_eq!(store.key().unwrap().to_bytes(), key.to_bytes());
    }

    #[test]
    fn a_folder_with_other_things_in_it_is_left_alone() {
        let dir = TempDir::new();
        set_mode(&dir.0, 0o755);
        fs::write(dir.0.join("web page"), "for everyone").unwrap();
        assert!(Store::open(&dir.0).is_err());
        assert_eq!(mode(&dir.0), 0o755);
    }

    #[test]
    fn a_sealed_key_without_a_sealer_is_unreadable() {
        let dir = TempDir::new();
        let (sealed, _) = sealed_store(&dir);
        sealed.key().unwrap();
        assert!(is_unreadable(Store::open(&dir.0).unwrap().key()));
    }
}
