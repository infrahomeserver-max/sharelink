use sharelink_core::{
    Appearance, ConnectionNews, DeviceInfo, HistoryEntry, Settings, Store, connect_to_pair,
    send_until_done,
};
use sharelink_net::{
    About, Connection, DiscoveryKey, Error, Inbound, Node, OnProgress, PairedDevice, Platform,
    SecretKey, SourceFile, receive, refuse_unpaired,
};
use std::fs;
use std::future::ready;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};
use tokio::sync::Notify;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("sharelink-core-{}-{n}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        Self(dir)
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn device(name: &str) -> PairedDevice {
    PairedDevice {
        id: SecretKey::generate().public(),
        name: name.into(),
        key: Some(DiscoveryKey::from_bytes([0x5a; 32])),
    }
}

#[test]
fn a_list_without_discovery_keys_still_works() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    let (old, new) = (device("old phone"), device("new phone"));
    fs::write(dir.0.join("devices"), format!("{}\told phone\n", old.id)).unwrap();
    let old = PairedDevice { key: None, ..old };
    assert_eq!(store.devices().unwrap(), std::slice::from_ref(&old));
    store.add(new.clone()).unwrap();
    assert_eq!(store.devices().unwrap(), [old.clone(), new]);

    fs::write(
        dir.0.join("devices"),
        format!("{}\tbad key\tname\n", old.id),
    )
    .unwrap();
    assert!(store.devices().is_err());
}

#[test]
fn only_the_last_5000_transfers_are_kept() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    // As an older version wrote it.
    let line = |time| format!("{time}\tout\t1\tphone\ta\t\n");
    let old: String = (0..5000).map(line).collect();
    fs::write(dir.0.join("history"), old).unwrap();
    for time in 5000..5005 {
        let entry = HistoryEntry {
            time,
            ..HistoryEntry::default()
        };
        store.add_history(entry).unwrap();
    }
    let times: Vec<u64> = store.history().unwrap().iter().map(|e| e.time).collect();
    assert_eq!(times, (5..5005).collect::<Vec<_>>());

    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = fs::metadata(dir.0.join("history")).unwrap().permissions();
        assert_eq!(mode.mode() & 0o777, 0o600, "only for this user");
    }

    // Not even text.
    fs::write(dir.0.join("history"), [0xff, 0, b'\n']).unwrap();
    assert_eq!(store.history().unwrap(), []);
}

#[test]
fn last_seen_is_kept_for_paired_devices_only() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    assert!(store.last_seen().is_empty());
    let (phone, stranger) = (device("phone"), device("stranger"));
    store.add(phone.clone()).unwrap();
    let seen = [(phone.id, 5), (stranger.id, 6)].into();
    store.save_last_seen(&seen).unwrap();
    assert_eq!(store.last_seen(), [(phone.id, 5)].into());

    let damaged = format!("{}\t7\nx\t1\n{}\t-1\n\u{0}", phone.id, stranger.id);
    fs::write(dir.0.join("seen"), damaged).unwrap();
    assert_eq!(store.last_seen(), [(phone.id, 7)].into());
    store.start_over().unwrap();
    assert!(store.last_seen().is_empty());
}

#[test]
fn key_and_devices_are_kept() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    let key = store.key().unwrap();
    assert_eq!(store.key().unwrap().to_bytes(), key.to_bytes());

    let (phone, laptop) = (device("phone"), device("laptop"));
    store.add(phone.clone()).unwrap();
    store.add(laptop.clone()).unwrap();
    assert_eq!(store.find("phone").unwrap(), phone);
    assert_eq!(store.find(&laptop.id.to_string()).unwrap(), laptop);
    store.remove(phone.id).unwrap();
    assert!(!store.is_paired(phone.id).unwrap());
    assert!(store.is_paired(laptop.id).unwrap());
    assert!(store.find("phone").is_err());

    store.add(device("laptop")).unwrap();
    assert!(store.find("laptop").is_err(), "the name is not unique");
}

#[test]
fn settings_are_kept_and_checked() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    assert!(!store.settings().unwrap().name.is_empty(), "has a default");
    let mut settings = Settings {
        name: "Büro PC".into(),
        folder: dir.0.join("with space"),
        reduce_animations: true,
        lan_access: true,
        appearance: Appearance::Dark,
    };
    let default = store.settings().unwrap();
    assert!(!default.lan_access, "opens nothing unless asked to");
    assert_eq!(default.appearance, Appearance::System);
    for appearance in [Appearance::System, Appearance::Light, Appearance::Dark] {
        settings.appearance = appearance;
        store.save_settings(&settings).unwrap();
        assert_eq!(store.settings().unwrap(), settings);
    }
    // As written by versions that did not have the last settings.
    fs::write(dir.0.join("settings"), "name\tOld\nfolder\t/in\n").unwrap();
    let old = store.settings().unwrap();
    assert_eq!((old.name.as_str(), old.reduce_animations), ("Old", false));
    assert!(!old.lan_access);
    assert_eq!(old.appearance, Appearance::System);
    // As a newer version could write it.
    fs::write(dir.0.join("settings"), "name\tNew\ntheme\tsepia\n").unwrap();
    let new = store.settings().unwrap();
    assert_eq!(
        (new.name.as_str(), new.appearance),
        ("New", Appearance::System)
    );
    for bad in ["", "  ", "\u{202e}\n"] {
        settings.name = bad.into();
        assert!(store.save_settings(&settings).is_err());
    }
    // Other devices would clean it in the same way.
    settings.name = "a\nfolder\t/etc\u{202e}".into();
    store.save_settings(&settings).unwrap();
    let saved = store.settings().unwrap();
    assert_eq!(saved.name, "afolder/etc");
    assert_eq!(saved.folder, settings.folder);
}

#[test]
fn a_typed_address_is_kept_until_the_device_is_removed() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    let (phone, laptop) = (device("phone"), device("laptop"));
    store.add(phone.clone()).unwrap();
    store.add(laptop.clone()).unwrap();
    let addr = "192.168.1.20:29417".parse().unwrap();
    store.set_address(phone.id, Some(addr)).unwrap();
    store.set_address(laptop.id, Some(addr)).unwrap();
    assert_eq!(store.addresses().get(&phone.id), Some(&addr));
    store.remove(phone.id).unwrap();
    assert_eq!(store.addresses().keys().collect::<Vec<_>>(), [&laptop.id]);
    store.start_over().unwrap();
    assert!(store.addresses().is_empty());
}

#[test]
fn what_devices_say_about_themselves_is_kept() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    let (phone, laptop, stranger) = (device("phone"), device("laptop"), device("x"));
    store.add(phone.clone()).unwrap();
    store.add(laptop.clone()).unwrap();
    let new = About {
        name: Some("New phone".into()),
        platform: Some(Platform::Android),
        version: Some("0.1.0-rc.1".into()),
    };
    assert!(store.met(phone.id, &new).unwrap());
    assert!(!store.met(phone.id, &new).unwrap(), "nothing is new");
    // An older version says less, which must not remove anything.
    assert!(!store.met(phone.id, &About::default()).unwrap());
    assert!(!store.met(stranger.id, &new).unwrap(), "not paired");

    let renamed = PairedDevice {
        name: "New phone".into(),
        ..phone.clone()
    };
    assert_eq!(store.devices().unwrap(), [renamed, laptop.clone()]);
    let info = DeviceInfo {
        platform: new.platform,
        version: new.version.clone(),
        removed_us: false,
    };
    assert_eq!(store.about(), [(phone.id, info.clone())].into());

    // It removed this device, and then talks to it again.
    assert!(store.mark_removed(phone.id, true).unwrap());
    assert!(!store.mark_removed(phone.id, true).unwrap());
    assert!(!store.mark_removed(stranger.id, true).unwrap());
    let removed = DeviceInfo {
        removed_us: true,
        ..info.clone()
    };
    assert_eq!(store.about(), [(phone.id, removed)].into());
    assert!(store.met(phone.id, &About::default()).unwrap());
    assert_eq!(store.about(), [(phone.id, info)].into());

    let damaged = format!("{}\tbeos\t\nx\tlinux\t1\n\u{0}", laptop.id);
    fs::write(dir.0.join("about"), damaged).unwrap();
    assert_eq!(
        store.about(),
        [(laptop.id, DeviceInfo::default())].into(),
        "an unknown platform is none"
    );
    store.start_over().unwrap();
    assert!(store.about().is_empty());
}

#[test]
fn a_name_cannot_add_a_device() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    let extra = device("x");
    store
        .add(device(&format!("evil\n{}\tfriend", extra.id)))
        .unwrap();
    assert_eq!(store.devices().unwrap().len(), 1);
    assert!(!store.is_paired(extra.id).unwrap());
}

#[test]
fn a_damaged_list_is_an_error_and_not_an_empty_list() {
    let dir = TempDir::new();
    let store = Store::open(&dir.0).unwrap();
    fs::write(dir.0.join("devices"), "nonsense").unwrap();
    assert!(store.devices().is_err());
    assert!(store.add(device("a")).is_err());
}

async fn node() -> (Node, [SocketAddr; 1]) {
    let node = Node::start(SecretKey::generate(), false).await.unwrap();
    let sockets = node.sockets();
    let port = sockets.iter().find(|s| s.is_ipv4()).unwrap().port();
    (node, [SocketAddr::from(([127, 0, 0, 1], port))])
}

async fn accept(node: &Node) -> Connection {
    match node.accept().await.unwrap().finish().await.unwrap() {
        Inbound::Transfer(conn) => conn,
        Inbound::Pairing(_) => panic!("expected a transfer"),
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn sending_continues_by_itself_after_losing_the_connection() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let path = src.0.join("big.bin");
    let data: Vec<u8> = (0..30 << 20).map(|i: u32| (i % 247) as u8).collect();
    fs::write(&path, &data).unwrap();
    let files = [SourceFile::new(&path).unwrap()];
    let ((a, _), (b, addrs)) = (node().await, node().await);
    let retries = Arc::new(AtomicU32::new(0));
    let limits = [10u64 << 20, 20 << 20];

    // What already arrived is still read after a connection ends, and with a
    // slow disk that can be the whole file. So the sender holds back the rest
    // until then. At most 8 more chunks of 1 MiB are under way.
    let (losses, lost) = tokio::sync::watch::channel(0);
    let hold: OnProgress = {
        let (retries, runtime) = (retries.clone(), tokio::runtime::Handle::current());
        Arc::new(move |p| {
            let attempt = retries.load(Ordering::SeqCst);
            let limit = limits.get(attempt as usize);
            if limit.is_some_and(|limit| p.file_done >= *limit) {
                let mut lost = lost.clone();
                let wait = async { lost.wait_for(|n| *n > attempt).await.map(|_| ()) };
                tokio::task::block_in_place(|| runtime.block_on(wait)).unwrap();
            }
        })
    };
    // In a task of its own, since holding back stops everything in the same task.
    let sender = {
        let (to, retries) = (b.id(), retries.clone());
        tokio::spawn(async move {
            let retry = |news: ConnectionNews| {
                if let ConnectionNews::Lost(_) = news {
                    retries.fetch_add(1, Ordering::SeqCst);
                }
            };
            let never = Notify::new();
            let addrs = || ready(addrs.to_vec());
            send_until_done(&a, to, addrs, &files, hold, retry, &never).await
        })
    };
    let receiver = async {
        for (attempt, limit) in limits.into_iter().enumerate() {
            let conn = accept(&b).await;
            let on_progress: OnProgress = {
                let (conn, losses) = (conn.clone(), losses.clone());
                Arc::new(move |p| {
                    if p.file_done >= limit {
                        conn.close(9u32.into(), b"simulated loss");
                        losses.send_replace(attempt as u32 + 1);
                    }
                })
            };
            let lost = receive(&conn, &b, &dst.0, |_| async { true }, on_progress).await;
            assert!(lost.is_err());
        }
        let conn = accept(&b).await;
        receive(&conn, &b, &dst.0, |_| async { true }, quiet()).await
    };
    let got = receiver.await;
    sender.await.unwrap().unwrap();
    assert!(fs::read(&got.unwrap()[0]).unwrap() == data);
    assert_eq!(retries.load(Ordering::SeqCst), 2);
}

#[tokio::test(flavor = "multi_thread")]
async fn an_unpaired_sender_is_refused_and_does_not_retry() {
    let src = TempDir::new();
    let path = src.0.join("a");
    fs::write(&path, "a").unwrap();
    let files = [SourceFile::new(&path).unwrap()];
    let ((a, _), (b, addrs)) = (node().await, node().await);
    let retry = must_not_retry;
    let never = Notify::new();
    let addrs = || ready(addrs.to_vec());
    let sender = send_until_done(&a, b.id(), addrs, &files, quiet(), retry, &never);
    let receiver = async {
        let conn = accept(&b).await;
        refuse_unpaired(&conn);
        conn.closed().await;
    };
    let (sent, ()) = tokio::join!(sender, receiver);
    assert!(matches!(sent, Err(Error::Removed)), "{sent:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pause_stops_sending_without_retrying() {
    let src = TempDir::new();
    let path = src.0.join("a");
    fs::write(&path, "a").unwrap();
    let files = [SourceFile::new(&path).unwrap()];
    let ((a, _), (b, addrs)) = (node().await, node().await);
    let pause = Notify::new();
    // Given before sending starts, it is kept until sending looks for it.
    pause.notify_one();
    let retry = must_not_retry;
    let addrs = || ready(addrs.to_vec());
    let sent = send_until_done(&a, b.id(), addrs, &files, quiet(), retry, &pause).await;
    assert!(matches!(sent, Err(Error::Paused)), "{sent:?}");
}

/// Turns away the first attempts to pair, like a device whose pairing screen is
/// closed. Returns whether pairing connected, how many attempts there were, and
/// how long it took.
async fn pair_with_failures(failures: u32) -> (bool, u32, Duration) {
    let ((a, _), (b, addrs)) = (node().await, node().await);
    b.allow_pairing(failures == 0);
    let id = b.id();
    let attempts = Arc::new(AtomicU32::new(0));
    let counter = attempts.clone();
    tokio::spawn(async move {
        // Every attempt is finished, not dropped. One starts with two packets, and
        // if it is dropped after the first, the second one counts as a new attempt.
        while let Some(attempt) = b.accept().await {
            let number = counter.fetch_add(1, Ordering::SeqCst) + 1;
            let b = b.clone();
            tokio::spawn(async move {
                let result = attempt.finish().await;
                b.allow_pairing(number >= failures);
                if let Ok(Inbound::Pairing(conn)) = result {
                    conn.closed().await;
                }
            });
        }
    });
    let start = Instant::now();
    let connected = connect_to_pair(&a, id, &addrs).await.is_ok();
    let took = start.elapsed();
    // A third attempt would come within this time.
    tokio::time::sleep(Duration::from_secs(4)).await;
    (connected, attempts.load(Ordering::SeqCst), took)
}

#[tokio::test(flavor = "multi_thread")]
async fn pairing_connects_at_once_if_it_can() {
    let (connected, attempts, took) = pair_with_failures(0).await;
    assert!(connected && attempts == 1, "{connected}, {attempts}");
    assert!(took < Duration::from_secs(3), "{took:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn pairing_tries_a_second_time_by_itself() {
    let (connected, attempts, took) = pair_with_failures(1).await;
    assert!(connected && attempts == 2, "{connected}, {attempts}");
    assert!(took >= Duration::from_secs(3), "{took:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn pairing_gives_up_after_the_second_attempt() {
    let (connected, attempts, _) = pair_with_failures(u32::MAX).await;
    assert!(!connected && attempts == 2, "{connected}, {attempts}");
}

fn must_not_retry(news: ConnectionNews) {
    assert!(!matches!(news, ConnectionNews::Lost(_)), "must not retry");
}

fn quiet() -> OnProgress {
    Arc::new(|_| {})
}
