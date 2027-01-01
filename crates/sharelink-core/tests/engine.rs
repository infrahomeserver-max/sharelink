//! The engine behind the app, with two devices on this computer.

use sharelink_core::{Engine, Event, Settings, Store, Unsent};
use sharelink_net::{
    Continues, Error, Invite, LAN_PORT, Node, Platform, SecretKey, SourceFile, VERSION,
    ask_to_continue, transfer_id,
};
use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::Duration;
use tokio::sync::mpsc::UnboundedReceiver;
use tokio::sync::{Mutex, MutexGuard};
use tokio::time::{Instant, timeout_at};

/// Large enough that a transfer can be stopped halfway.
const BIG: usize = 400 << 20;

struct Device {
    engine: Engine,
    events: UnboundedReceiver<Event>,
    name: &'static str,
    dir: PathBuf,
    /// The size of each large file that arrives, and since when all of it is
    /// stored.
    arriving: HashMap<u32, (u64, Option<Instant>)>,
    /// Held by the one test that has a large file. The last field, so that it
    /// is released after the files are deleted.
    big: Option<MutexGuard<'static, ()>>,
}

impl Drop for Device {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.dir);
    }
}

impl Device {
    async fn new(name: &'static str) -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("sharelink-engine-{}-{n}", std::process::id()));
        fs::create_dir_all(dir.join("in")).unwrap();
        Self::open(name, dir).await
    }

    async fn open(name: &'static str, dir: PathBuf) -> Self {
        let (engine, events) = Self::start(name, &dir).await;
        Self {
            engine,
            events,
            name,
            dir,
            arriving: HashMap::new(),
            big: None,
        }
    }

    async fn start(name: &str, dir: &std::path::Path) -> (Engine, UnboundedReceiver<Event>) {
        Self::start_with(name, dir, false).await
    }

    async fn start_with(
        name: &str,
        dir: &std::path::Path,
        lan_access: bool,
    ) -> (Engine, UnboundedReceiver<Event>) {
        let store = Store::open(&dir.join("store")).unwrap();
        let settings = Settings {
            name: name.into(),
            folder: dir.join("in"),
            reduce_animations: false,
            lan_access,
            appearance: Default::default(),
            transfer_view: Default::default(),
        };
        store.save_settings(&settings).unwrap();
        let key = store.key().unwrap();
        Engine::start(store, key, false).await.unwrap()
    }

    fn address(&self) -> SocketAddr {
        let sockets = self.engine.sockets();
        let port = sockets.iter().find(|s| s.is_ipv4()).unwrap().port();
        SocketAddr::from(([127, 0, 0, 1], port))
    }

    fn link(&self) -> String {
        let mut invite: Invite = self.engine.begin_pairing().unwrap().link.parse().unwrap();
        invite.addrs = vec![self.address()];
        invite.to_string()
    }

    /// Skips events until one gives a value. Fails after 30 seconds in which
    /// nothing happened. Only a transfer that gets further counts as something,
    /// so a slow computer may take longer, but one that is stuck or starts
    /// again and again may not.
    async fn wait<T>(&mut self, mut pick: impl FnMut(&Event) -> Option<T>) -> T {
        let limit = Duration::from_secs(30);
        let mut deadline = Instant::now() + limit;
        let mut furthest = HashMap::new();
        let mut seen = Vec::new();
        loop {
            let event = match timeout_at(deadline, self.events.recv()).await {
                Ok(event) => event.expect("the engine stopped"),
                Err(_) => {
                    let why = self.look_why(&mut pick).await;
                    panic!("{} {why}. It saw only {seen:?}", self.name)
                }
            };
            self.time_finish(&event);
            if let Some(value) = pick(&event) {
                return value;
            }
            if let Event::Progress { transfer, done } = &event {
                let before = furthest.entry(*transfer).or_insert(0);
                if *done > *before {
                    *before = *done;
                    deadline = Instant::now() + limit;
                }
            }
            seen.push(event);
        }
    }

    /// Says how long a large file took from the last byte stored until it was
    /// finished, which is mostly the flush to disk.
    fn time_finish(&mut self, event: &Event) {
        match event {
            Event::Started {
                transfer,
                incoming: true,
                total,
                ..
            } if *total >= BIG as u64 => {
                self.arriving.insert(*transfer, (*total, None));
            }
            Event::Progress { transfer, done } => {
                if let Some((total, stored)) = self.arriving.get_mut(transfer)
                    && done == total
                {
                    stored.get_or_insert_with(Instant::now);
                }
            }
            Event::Finished { transfer, .. } => {
                if let Some((_, Some(stored))) = self.arriving.remove(transfer) {
                    say(&format!("finish step took {:?}", stored.elapsed()));
                }
            }
            _ => {}
        }
    }

    /// The test has failed already. This only finds out whether the event comes
    /// late or never, and whether the disk is what takes so long.
    async fn look_why<T>(&mut self, pick: &mut impl FnMut(&Event) -> Option<T>) -> String {
        let stored = self.arriving.values().find_map(|(_, stored)| *stored);
        let stored = stored.map(|since| since.elapsed());
        say(&format!(
            "stuck, everything stored since {stored:?}, in a flush: {}",
            in_flush()
        ));
        let begin = Instant::now();
        let mut flushing = 0;
        for look in 1..=90 {
            flushing += u32::from(in_flush());
            let next = begin + Duration::from_secs(look);
            while let Ok(Some(event)) = timeout_at(next, self.events.recv()).await {
                self.time_finish(&event);
                if pick(&event).is_some() {
                    let late = begin.elapsed();
                    return format!(
                        "was {late:?} too late, in a flush at {flushing} of {look} looks"
                    );
                }
            }
        }
        format!("was stuck for 90 more seconds, in a flush at {flushing} of 90 looks")
    }

    async fn answer_offer(&mut self, yes: bool) {
        let question = self.wait(offer).await;
        self.engine.answer(question, yes);
    }

    fn file(&self, name: &str, size: usize) -> (PathBuf, Vec<u8>) {
        // Repeating a block is much faster than computing every byte.
        let block: Vec<u8> = (0..239).map(|i| (i * 11 % 239) as u8).collect();
        let mut data = block.repeat(size / block.len() + 1);
        data.truncate(size);
        let path = self.dir.join(name);
        fs::write(&path, &data).unwrap();
        (path, data)
    }

    /// A file of 400 MB. Only one test at a time has one: several that flush
    /// theirs together can keep a slow disk busy for longer than `wait` waits,
    /// as in CI run 53091471991.
    async fn big_file(&mut self) -> (PathBuf, Vec<u8>) {
        static ONE: Mutex<()> = Mutex::const_new(());
        self.big = Some(ONE.lock().await);
        self.file("big", BIG)
    }
}

/// Writes past the test harness, which hides what passing tests print.
fn say(text: &str) {
    let test = std::thread::current().name().unwrap_or("?").to_owned();
    let _ = writeln!(std::io::stderr(), "{test}: {text}");
}

/// Whether a thread of this program waits for the disk in `fsync` or
/// `fdatasync`. Known only on Linux, and false elsewhere.
fn in_flush() -> bool {
    let calls = match std::env::consts::ARCH {
        "x86_64" => ["74", "75"],
        _ => ["82", "83"],
    };
    let Ok(threads) = fs::read_dir("/proc/self/task") else {
        return false;
    };
    threads.flatten().any(|thread| {
        let call = fs::read_to_string(thread.path().join("syscall")).unwrap_or_default();
        calls.contains(&call.split(' ').next().unwrap_or_default())
    })
}

fn offer(e: &Event) -> Option<u32> {
    match e {
        Event::OfferQuestion { question, .. } => Some(*question),
        _ => None,
    }
}

fn finished(e: &Event) -> Option<(u32, Vec<PathBuf>)> {
    match e {
        Event::Finished {
            transfer, paths, ..
        } => Some((*transfer, paths.clone())),
        Event::Failed { message, .. } => panic!("failed: {message}"),
        _ => None,
    }
}

fn failed(e: &Event) -> Option<String> {
    match e {
        Event::Failed { message, .. } => Some(message.clone()),
        _ => None,
    }
}

fn progress(e: &Event) -> Option<u32> {
    match e {
        Event::Progress { transfer, .. } => Some(*transfer),
        _ => None,
    }
}

async fn paired() -> (Device, Device) {
    let (a, mut b) = (Device::new("laptop").await, Device::new("phone").await);
    pair(&a, &mut b).await;
    (a, b)
}

/// `a` must be called "laptop", and `b` "phone".
async fn pair(a: &Device, b: &mut Device) {
    let link = b.link();
    let engine = a.engine.clone();
    let join = tokio::spawn(async move { engine.pair_with_link(&link).await });
    let question = b.wait(|e| match e {
        Event::PairQuestion {
            question,
            name,
            code,
        } => {
            assert_eq!((name.as_str(), code), ("laptop", &None));
            Some(*question)
        }
        _ => None,
    });
    let question = question.await;
    b.engine.answer(question, true);
    assert_eq!(join.await.unwrap().unwrap(), "phone");
    let paired = b.wait(|e| match e {
        Event::Paired { id, name } => Some((*id, name.clone())),
        _ => None,
    });
    // Names need not be unique, so the ID says which one is new.
    assert_eq!(paired.await, (a.engine.id(), "laptop".to_owned()));
}

#[tokio::test(flavor = "multi_thread")]
async fn four_devices_exchange_files_at_the_same_time() {
    let mut a = Device::new("laptop").await;
    let mut others = Vec::new();
    for _ in 0..3 {
        let mut b = Device::new("phone").await;
        pair(&a, &mut b).await;
        others.push(b);
    }
    // One to all, and all to one, with the same name each time.
    let (path, data) = a.file("to-all.bin", 30 << 20);
    for b in &others {
        a.engine
            .send(b.engine.id(), vec![path.clone()])
            .await
            .unwrap();
        let back = b.file("to-one.bin", 20 << 20).0;
        b.engine.send(a.engine.id(), vec![back]).await.unwrap();
    }
    for b in &mut others {
        b.answer_offer(true).await;
    }
    for _ in 0..3 {
        a.answer_offer(true).await;
    }
    for b in &mut others {
        // One sent and one received, in any order.
        let mut paths = b.wait(finished).await.1;
        paths.extend(b.wait(finished).await.1);
        assert_eq!(paths.len(), 1);
        assert!(fs::read(&paths[0]).unwrap() == data);
    }
    // `wait` can skip what ended while the offers were answered, so the
    // history tells whether everything ended well.
    let done = async {
        while a.engine.history().unwrap().len() < 6 {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    };
    tokio::time::timeout(Duration::from_secs(30), done)
        .await
        .expect("not all transfers ended");
    let history = a.engine.history().unwrap();
    assert!(history.iter().all(|e| e.error.is_none()), "{history:?}");
    let received: Vec<_> = fs::read_dir(a.dir.join("in"))
        .unwrap()
        .map(|f| f.unwrap().path())
        .collect();
    assert_eq!(received.len(), 3, "none was overwritten: {received:?}");
    for path in received {
        assert!(fs::read(path).unwrap() == data[..20 << 20]);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn sending_continues_after_the_app_was_closed() {
    let (mut a, mut b) = paired().await;
    let (path, data) = a.big_file().await;
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    b.wait(progress).await;
    a.engine.stop().await;
    b.wait(|e| matches!(e, Event::Waiting { .. }).then_some(()))
        .await;

    // Nobody has to choose the files again.
    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    let label = a.wait(|e| match e {
        Event::Started { label, .. } => Some(label.clone()),
        _ => None,
    });
    assert_eq!(label.await, "big");
    let transfer = a.wait(paused).await;
    a.engine.add_address(b.engine.id(), b.address());
    a.engine.resume(transfer).unwrap();
    let (_, paths) = b
        .wait(|e| {
            assert_eq!(offer(e), None, "asked again");
            finished(e)
        })
        .await;
    assert!(fs::read(&paths[0]).unwrap() == data);
    a.wait(finished).await;

    // A transfer that is done does not come back.
    let store = Store::open(&a.dir.join("store")).unwrap();
    assert_eq!(store.unsent().unwrap(), []);
}

#[tokio::test(flavor = "multi_thread")]
async fn files_that_are_gone_are_not_offered_again() {
    let (mut a, b) = paired().await;
    a.engine.stop().await;
    let store = Store::open(&a.dir.join("store")).unwrap();
    let unsent = |name: &str| Unsent {
        to: b.engine.id(),
        paths: vec![a.dir.join(name)],
    };
    let there = a.file("there", 5).0;
    store
        .save_unsent([&unsent("gone"), &unsent("there")])
        .unwrap();
    assert!(there.exists());
    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    assert_eq!(a.wait(paused).await, 2);
    assert!(a.engine.resume(1).is_err());
    assert_eq!(store.unsent().unwrap().len(), 1);
}

#[tokio::test(flavor = "multi_thread")]
async fn unpairing_ends_what_is_being_sent() {
    let (mut a, mut b) = paired().await;
    let path = a.big_file().await.0;
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    b.wait(progress).await;
    a.engine.unpair(b.engine.id()).unwrap();
    assert!(a.wait(failed).await.contains("cancelled"));
    assert!(b.wait(failed).await.contains("cancelled"));
}

#[tokio::test(flavor = "multi_thread")]
async fn files_go_both_ways_after_pairing_once() {
    let (mut a, mut b) = paired().await;
    for _ in 0..2 {
        let (path, data) = a.file("photo.jpg", 3_000_000);
        a.engine.send(b.engine.id(), vec![path]).await.unwrap();
        b.answer_offer(true).await;
        let (_, paths) = b.wait(finished).await;
        assert_eq!(paths, [b.dir.join("in/photo.jpg")]);
        assert!(fs::read(&paths[0]).unwrap() == data);
        a.wait(finished).await;
        std::mem::swap(&mut a, &mut b);
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_new_name_reaches_the_other_device_with_the_next_transfer() {
    let (mut a, mut b) = paired().await;
    for (device, name) in [(&a, "New laptop\u{202e}"), (&b, "New phone")] {
        let mut settings = device.engine.settings();
        settings.name = name.into();
        device.engine.set_settings(settings).unwrap();
    }
    assert_eq!(a.engine.settings().name, "New laptop", "cleaned at once");
    let path = a.file("a", 10).0;
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    let asked = b.wait(|e| match e {
        Event::OfferQuestion { question, from, .. } => Some((*question, from.clone())),
        _ => None,
    });
    let (question, from) = asked.await;
    assert_eq!(from, "New laptop", "already in the question");
    b.engine.answer(question, true);
    a.wait(changed).await;
    b.wait(finished).await;
    for (device, name) in [(&a, "New phone"), (&b, "New laptop")] {
        let other = device.engine.devices().unwrap().remove(0);
        assert_eq!(other.name, name);
        let about = &device.engine.about_devices()[&other.id];
        assert_eq!(about.platform, Platform::this_device());
        assert_eq!(about.version.as_deref(), Some(VERSION));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn both_sides_know_how_a_transfer_is_connected() {
    let (mut a, mut b) = paired().await;
    let path = a.big_file().await.0;
    // The speed is known from the second look on, a second after the first. A
    // fast computer sends 400 MB in less. The rest is empty and takes no time
    // to write, and the test ends long before all of it is sent.
    let file = fs::File::options().write(true).open(&path).unwrap();
    file.set_len(5 * BIG as u64).unwrap();
    drop(file);
    let sent = a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    let started = b.wait(|e| match e {
        Event::Started { transfer, id, .. } => Some((*transfer, *id)),
        _ => None,
    });
    let (received, from) = started.await;
    assert_eq!(from, a.engine.id());
    let link = |e: &Event| match e {
        Event::Link { transfer, link } => Some((*transfer, link.clone())),
        _ => None,
    };
    let (to_a, to_b) = (a.engine.sockets(), b.engine.sockets());
    for (device, transfer, peer) in [(&mut a, sent, to_b), (&mut b, received, to_a)] {
        let (number, link) = device.wait(link).await;
        assert_eq!(number, transfer);
        let ports: Vec<_> = peer.iter().map(SocketAddr::port).collect();
        assert!(ports.contains(&link.address.port()), "{link:?}");
        assert!(link.shortest <= link.report.round_trip, "{link:?}");
        // Not known at the first look, which has nothing to compare with.
        let measured = |e: &Event| match e {
            Event::Link { link, .. } => link.speed.filter(|speed| *speed > 0),
            _ => None,
        };
        if measured(&Event::Link { transfer, link }).is_none() {
            device.wait(measured).await;
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn nearby_pairing_shows_the_same_code_on_both() {
    let (mut a, mut b) = (Device::new("a").await, Device::new("b").await);
    let names = [&a, &b].map(|d| d.engine.begin_pairing().unwrap().name);
    // Renewing the link keeps the name.
    assert_eq!(b.engine.begin_pairing().unwrap().name, names[1]);
    a.engine.add_address(b.engine.id(), b.address());
    let (engine, id) = (a.engine.clone(), b.engine.id());
    let join = tokio::spawn(async move { engine.pair_nearby(id).await });
    let pick = |e: &Event| match e {
        Event::PairQuestion {
            question,
            name,
            code,
        } => Some((*question, code.clone().unwrap(), name.clone())),
        _ => None,
    };
    let (ours, theirs) = (a.wait(pick).await, b.wait(pick).await);
    assert_eq!(ours.1, theirs.1);
    assert_eq!([theirs.2, ours.2], names, "real names are not shown yet");
    a.engine.answer(ours.0, true);
    b.engine.answer(theirs.0, true);
    join.await.unwrap().unwrap();
    assert_eq!(a.engine.devices().unwrap()[0].name, "b");
    b.wait(|e| matches!(e, Event::Paired { .. }).then_some(()))
        .await;
    assert_eq!(b.engine.devices().unwrap()[0].name, "a");
    // The next time, nobody can tell that it is the same device.
    assert_ne!(b.engine.begin_pairing().unwrap().name, names[1]);
}

#[tokio::test(flavor = "multi_thread")]
async fn pairing_needs_an_open_pairing_screen() {
    let (a, b) = (Device::new("a").await, Device::new("b").await);
    let link = b.link();
    b.engine.end_pairing();
    assert!(a.engine.pair_with_link(&link).await.is_err());
    assert!(a.engine.devices().unwrap().is_empty());
    assert!(b.engine.devices().unwrap().is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn declining_an_offer_fails_it_for_the_sender() {
    let (mut a, mut b) = paired().await;
    let path = a.file("a", 10).0;
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(false).await;
    assert!(a.wait(failed).await.contains("declined"));
    assert_eq!(fs::read_dir(b.dir.join("in")).unwrap().count(), 0);
}

#[tokio::test(flavor = "multi_thread")]
async fn ended_transfers_are_in_the_history_of_both() {
    let (mut a, mut b) = paired().await;
    for (name, yes) in [("one.txt", false), ("two.txt", true)] {
        let path = a.file(name, 10).0;
        a.engine.send(b.engine.id(), vec![path]).await.unwrap();
        b.answer_offer(yes).await;
        if yes {
            a.wait(finished).await;
            b.wait(finished).await;
        } else {
            a.wait(failed).await;
        }
    }
    let sent = a.engine.history().unwrap();
    let labels: Vec<_> = sent.iter().map(|e| e.label.as_str()).collect();
    assert_eq!(labels, ["two.txt", "one.txt"], "newest first");
    assert_eq!((sent[0].peer.as_str(), sent[0].total), ("phone", 10));
    assert!(!sent[0].incoming && sent[0].time > 1_700_000_000);
    assert_eq!(sent[0].error, None);
    assert!(sent[1].error.as_ref().unwrap().contains("declined"));

    // An offer that was never accepted is not a transfer for the receiver.
    let received = b.engine.history().unwrap();
    assert_eq!(received.len(), 1);
    assert!(received[0].incoming);
    assert_eq!(received[0].label, "two.txt");
    assert_eq!(received[0].peer_id, a.engine.id().to_string());
    let saved = received[0].path.as_ref().unwrap();
    assert_eq!(fs::read(saved).unwrap().len(), 10);
    assert_eq!(sent[0].path, None, "only for received files");

    // Kept when the app is opened again, until it is cleared.
    a.engine.stop().await;
    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    assert_eq!(a.engine.history().unwrap(), sent);
    a.engine.clear_history().unwrap();
    a.engine.clear_history().unwrap();
    assert_eq!(a.engine.history().unwrap(), []);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_sender_can_cancel() {
    cancel_from(true).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_receiver_can_cancel() {
    cancel_from(false).await;
}

async fn cancel_from(sender: bool) {
    let (mut a, mut b) = paired().await;
    let path = a.big_file().await.0;
    let sent = a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    let received = b.wait(progress).await;
    if sender {
        a.engine.cancel(sent);
    } else {
        b.engine.cancel(received);
    }
    let no_retry = |e: &Event| {
        assert!(!matches!(e, Event::Waiting { .. }), "must not wait");
        failed(e)
    };
    assert!(a.wait(no_retry).await.contains("cancelled"));
    assert!(b.wait(no_retry).await.contains("cancelled"));
}

fn paused(e: &Event) -> Option<u32> {
    match e {
        Event::Paused { transfer, .. } => Some(*transfer),
        Event::Waiting { .. } => panic!("must not wait"),
        Event::Failed { message, .. } => panic!("failed: {message}"),
        _ => None,
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn the_sender_can_pause_and_continue() {
    pause_from(true).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_receiver_can_pause_and_the_sender_continues() {
    pause_from(false).await;
}

async fn pause_from(sender: bool) {
    let (mut a, mut b) = paired().await;
    let (path, data) = a.big_file().await;
    let sent = a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    let received = b.wait(progress).await;
    if sender {
        a.engine.pause(sent);
    } else {
        b.engine.pause(received);
    }
    assert_eq!(a.wait(paused).await, sent);
    assert_eq!(b.wait(paused).await, received);

    if sender {
        // What the sender's user paused, the receiver cannot continue.
        b.engine.resume(received).unwrap();
        let answer = b.wait(stopped).await;
        assert_eq!(answer, (Some("Paused on laptop".into()), true));
    }
    a.engine.resume(sent).unwrap();
    let (number, paths) = b
        .wait(|e| {
            assert_eq!(offer(e), None, "asked again");
            finished(e)
        })
        .await;
    assert_eq!(number, received);
    assert!(fs::read(&paths[0]).unwrap() == data);
    assert_eq!(a.wait(finished).await.0, sent);
}

/// The paused transfer, and the last number that was shown before.
async fn paused_at(device: &mut Device) -> (u32, Option<u64>) {
    let mut last = None;
    let transfer = device.wait(|e| {
        if let Event::Progress { done, .. } = e {
            last = Some(*done);
        }
        paused(e)
    });
    let transfer = transfer.await;
    (transfer, last)
}

/// The reason of a pause, and whether `resume` can help.
fn stopped(e: &Event) -> Option<(Option<String>, bool)> {
    match e {
        Event::Paused {
            reason, can_resume, ..
        } => Some((reason.clone(), *can_resume)),
        Event::Failed { message, .. } => panic!("failed: {message}"),
        _ => None,
    }
}

/// How a transfer continues after the sender's app was closed.
#[derive(Clone, Copy, PartialEq)]
enum Again {
    Sent,
    AskedBefore,
    AskedAfter,
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pause_and_a_closed_sender_lose_nothing() {
    after_a_pause_and_a_closed_sender(Again::Sent).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_receiver_can_continue_before_the_sender_is_back() {
    after_a_pause_and_a_closed_sender(Again::AskedBefore).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_receiver_can_continue_once_the_sender_is_back() {
    after_a_pause_and_a_closed_sender(Again::AskedAfter).await;
}

/// The receiver paused, and the sender runs all the time.
#[tokio::test(flavor = "multi_thread")]
async fn the_receiver_can_pause_and_continue() {
    let (mut a, mut b) = paired().await;
    let (path, data) = a.big_file().await;
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    let received = b.wait(progress).await;
    b.engine.pause(received);
    assert_eq!(b.wait(stopped).await, (None, true));
    a.wait(paused).await;
    b.engine.resume(received).unwrap();
    let (number, paths) = b
        .wait(|e| {
            assert_eq!(offer(e), None, "asked again");
            finished(e)
        })
        .await;
    assert_eq!(number, received);
    assert!(fs::read(&paths[0]).unwrap() == data);
    a.wait(finished).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_receiver_is_told_that_the_sender_no_longer_has_the_transfer() {
    let (mut a, mut b) = paired().await;
    let path = a.big_file().await.0;
    let sent = a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    let received = b.wait(progress).await;
    b.engine.pause(received);
    b.wait(paused).await;
    a.wait(paused).await;
    a.engine.cancel(sent);
    a.wait(failed).await;
    b.engine.resume(received).unwrap();
    let why = "laptop no longer has it. Send it again on laptop";
    assert_eq!(b.wait(stopped).await, (Some(why.into()), false));
}

/// Only the device that a transfer goes to can ask for it.
#[tokio::test(flavor = "multi_thread")]
async fn nobody_else_can_make_a_device_send() {
    let (mut a, mut b) = paired().await;
    let mut c = Device::new("phone").await;
    pair(&a, &mut c).await;
    let path = a.big_file().await.0;
    let files = [SourceFile::new(&path).unwrap()];
    let id = transfer_id(a.engine.id(), b.engine.id(), &files);
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    let received = b.wait(progress).await;
    b.engine.pause(received);
    a.wait(paused).await;

    // The devices as an attacker who has their keys would run them.
    let (mut nodes, to) = (Vec::new(), a.address());
    for device in [&b, &c] {
        device.engine.stop().await;
        let key = Store::open(&device.dir.join("store"))
            .unwrap()
            .key()
            .unwrap();
        nodes.push(Node::start(key, false).await.unwrap());
    }
    nodes.push(Node::start(SecretKey::generate(), false).await.unwrap());
    let ask = async |node: &Node, id| {
        let conn = node.connect(a.engine.id(), &[to]).await.unwrap();
        ask_to_continue(&conn, id).await
    };
    let mut wrong = id;
    wrong[15] ^= 1;
    assert_eq!(ask(&nodes[0], wrong).await.unwrap(), Continues::Gone);
    assert_eq!(ask(&nodes[1], id).await.unwrap(), Continues::Gone);
    let stranger = ask(&nodes[2], id).await;
    assert!(matches!(stranger, Err(Error::Removed)), "{stranger:?}");
    while let Ok(event) = a.events.try_recv() {
        assert!(!matches!(event, Event::Started { .. }), "it sends");
    }
    // The same request from the right device works.
    assert_eq!(ask(&nodes[0], id).await.unwrap(), Continues::Yes);
    a.wait(|e| matches!(e, Event::Started { .. }).then_some(()))
        .await;
}

/// Paused on the phone, then the laptop's app is closed and opened again. Only
/// the missing part may be sent.
async fn after_a_pause_and_a_closed_sender(again: Again) {
    let (mut a, mut b) = paired().await;
    let (path, data) = a.big_file().await;
    a.engine
        .send(b.engine.id(), vec![path.clone()])
        .await
        .unwrap();
    b.answer_offer(true).await;
    let (first, shown) = b
        .wait(|e| match e {
            Event::Progress { transfer, done } if *done >= 100 << 20 => Some((*transfer, *done)),
            _ => None,
        })
        .await;
    b.engine.pause(first);
    let (number, stored) = paused_at(&mut b).await;
    assert_eq!(number, first);
    let shown = stored.unwrap_or(shown);
    // Both show the same, although the sender had handed over more.
    assert_eq!(paused_at(&mut a).await.1, Some(shown));
    a.engine.stop().await;

    if again == Again::AskedBefore {
        b.engine.resume(first).unwrap();
        let waits = b.wait(|e| match e {
            Event::Waiting { can_resume, .. } => Some(*can_resume),
            _ => None,
        });
        assert!(!waits.await, "it is being tried already");
    }
    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    a.engine.add_address(b.engine.id(), b.address());
    b.engine.add_address(a.engine.id(), a.address());
    match again {
        Again::Sent => drop(a.engine.send(b.engine.id(), vec![path]).await.unwrap()),
        Again::AskedBefore => {}
        Again::AskedAfter => b.engine.resume(first).unwrap(),
    }
    // The first number is what was kept.
    let kept = b
        .wait(|e| match e {
            Event::Progress { transfer, done } => Some((*transfer, *done)),
            Event::Failed { message, .. } => panic!("failed: {message}"),
            _ => {
                assert_eq!(offer(e), None, "asked again");
                None
            }
        })
        .await;
    assert_eq!(kept.0, first);
    let (kept, total) = (kept.1, data.len() as u64);
    assert!(kept == shown && kept < total, "{kept} after {shown}");
    let (second, paths) = b.wait(finished).await;
    assert_eq!(first, second);
    assert!(fs::read(&paths[0]).unwrap() == data);

    let network = a.wait(|e| match e {
        Event::Finished { network, .. } => network.clone(),
        Event::Failed { message, .. } => panic!("failed: {message}"),
        _ => None,
    });
    let network = network.await;
    // No packet is larger than 1500 bytes. Lost ones have to be sent again.
    let sent = (network.packets - network.lost) * 1500;
    let missing = total - kept;
    assert!(sent < missing + missing / 2, "{sent} for {missing}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_paused_transfer_can_be_cancelled() {
    let (mut a, mut b) = paired().await;
    let path = a.big_file().await.0;
    let sent = a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    b.answer_offer(true).await;
    b.wait(progress).await;
    a.engine.pause(sent);
    a.wait(paused).await;
    a.engine.cancel(sent);
    assert!(a.wait(failed).await.contains("cancelled"));
    assert!(a.engine.resume(sent).is_err());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_resumed_transfer_is_not_asked_about_again() {
    let (mut a, mut b) = paired().await;
    let (path, data) = a.big_file().await;
    a.engine
        .send(b.engine.id(), vec![path.clone()])
        .await
        .unwrap();
    b.answer_offer(true).await;
    let first = b.wait(progress).await;
    a.engine.stop().await;
    b.wait(|e| matches!(e, Event::Waiting { .. }).then_some(()))
        .await;

    // The app is opened again, and the same file is sent.
    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    a.engine.add_address(b.engine.id(), b.address());
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    let (second, paths) = b
        .wait(|e| {
            assert_eq!(offer(e), None, "asked again");
            finished(e)
        })
        .await;
    assert_eq!(first, second);
    assert!(fs::read(&paths[0]).unwrap() == data);
}

#[tokio::test(flavor = "multi_thread")]
async fn old_unfinished_files_are_removed_with_a_notice() {
    let dir = std::env::temp_dir().join(format!("sharelink-engine-old-{}", std::process::id()));
    fs::create_dir_all(dir.join("in")).unwrap();
    let part = dir.join("in/.sharelink-0123456789abcdef0123456789abcdef.part");
    fs::write(&part, vec![0; 1000]).unwrap();
    let file = fs::File::options().write(true).open(&part).unwrap();
    let week_ago = std::time::SystemTime::now() - Duration::from_secs(8 * 24 * 3600);
    file.set_modified(week_ago).unwrap();
    drop(file);

    let mut device = Device::open("laptop", dir).await;
    let removed = device.wait(|e| match e {
        Event::RemovedOld { files, bytes } => Some((*files, *bytes)),
        _ => None,
    });
    assert_eq!(removed.await, (1, 1000));
    assert!(!part.exists());
}

fn removed_us(device: &Device, other: &Device) -> bool {
    let id = other.engine.id();
    assert!(device.engine.devices().unwrap().iter().any(|d| d.id == id));
    let about = device.engine.about_devices();
    about.get(&id).is_some_and(|info| info.removed_us)
}

fn changed(e: &Event) -> Option<()> {
    matches!(e, Event::DevicesChanged).then_some(())
}

#[tokio::test(flavor = "multi_thread")]
async fn a_removed_device_is_told_and_cannot_send() {
    let (mut a, mut b) = paired().await;
    b.engine.unpair(a.engine.id()).unwrap();
    a.wait(changed).await;
    assert!(removed_us(&a, &b), "it stays in the list");
    let path = a.file("a", 10).0;
    let to = b.engine.id();
    a.engine.send(to, vec![path.clone()]).await.unwrap();
    assert!(a.wait(failed).await.contains("removed this one"));

    // Pairing again makes everything as before.
    pair(&a, &mut b).await;
    assert!(!removed_us(&a, &b));
    a.engine.send(to, vec![path]).await.unwrap();
    b.answer_offer(true).await;
    b.wait(finished).await;
    a.wait(finished).await;
    assert!(!removed_us(&a, &b));
}

#[tokio::test(flavor = "multi_thread")]
async fn a_device_that_was_off_finds_out_later_that_it_was_removed() {
    let (mut a, b) = paired().await;
    a.engine.stop().await;
    b.engine.unpair(a.engine.id()).unwrap();
    assert!(b.engine.devices().unwrap().is_empty(), "does not wait");

    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    assert!(!removed_us(&a, &b), "it cannot know yet");
    a.engine.add_address(b.engine.id(), b.address());
    let path = a.file("a", 10).0;
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    assert!(a.wait(failed).await.contains("removed this one"));
    assert!(removed_us(&a, &b));

    // Known after a restart too, until the user removes the entry.
    a.engine.stop().await;
    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    assert!(removed_us(&a, &b));
    a.engine.unpair(b.engine.id()).unwrap();
    assert!(a.engine.devices().unwrap().is_empty());
}

/// The only test that uses the fixed port, since tests run at the same time.
/// Without mDNS, the devices can reach each other only by a known address.
#[tokio::test(flavor = "multi_thread")]
async fn a_paired_device_can_be_reached_by_its_typed_address() {
    let (mut a, mut b) = paired().await;
    let (to_b, stranger) = (b.engine.id(), Device::new("stranger").await);
    let normal = b.engine.lan();
    assert_eq!((normal.active, normal.problem), (false, None));
    assert_eq!(normal.addresses, []);

    // Twice, since the port must be free again right after a stop.
    for _ in 0..2 {
        b.engine.stop().await;
        (b.engine, b.events) = Device::start_with("phone", &b.dir, true).await;
        let lan = b.engine.lan();
        assert_eq!((lan.active, lan.problem), (true, None));
        assert_eq!(b.address().port(), LAN_PORT);
        let private = |addr: &SocketAddr| addr.port() == LAN_PORT && !addr.ip().is_loopback();
        assert!(lan.addresses.iter().all(private), "{:?}", lan.addresses);
    }

    // A restart forgets the address from pairing. The setting is off here.
    a.engine.stop().await;
    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    a.engine.set_address(to_b, "127.0.0.1").unwrap();
    let off = a.engine.try_address(to_b).await.unwrap_err();
    assert!(off.contains("turned off"), "{off}");
    let (path, data) = a.file("a", 1000);
    a.engine.send(to_b, vec![path.clone()]).await.unwrap();
    let waiting = a.wait(|e| matches!(e, Event::Waiting { .. }).then_some(()));
    waiting.await;

    // The port is taken by the other one, which must not stop this one.
    a.engine.stop().await;
    (a.engine, a.events) = Device::start_with("laptop", &a.dir, true).await;
    let lan = a.engine.lan();
    assert!(!lan.active && lan.addresses.is_empty());
    assert!(lan.problem.unwrap().contains("29417"));
    let transfer = a.wait(paused).await;
    a.engine.cancel(transfer);
    a.wait(failed).await;

    a.engine.try_address(to_b).await.unwrap();
    a.engine.send(to_b, vec![path]).await.unwrap();
    let question = b.wait(|e| {
        let news = matches!(e, Event::DevicesChanged);
        assert!(news || offer(e).is_some(), "the try was noticed: {e:?}");
        offer(e)
    });
    let question = question.await;
    b.engine.answer(question, true);
    let (_, paths) = b.wait(finished).await;
    assert!(fs::read(&paths[0]).unwrap() == data);
    a.wait(finished).await;

    // An address does not make a device paired, and leads to no other device.
    let id = stranger.engine.id();
    assert!(a.engine.set_address(id, "127.0.0.1").is_err());
    let port = stranger.address().port();
    let wrong = format!("127.0.0.1:{port}");
    a.engine.set_address(to_b, &wrong).unwrap();
    let wrong = a.engine.try_address(to_b).await.unwrap_err();
    assert!(wrong.contains("does not answer"), "{wrong}");
    assert!(a.engine.set_address(to_b, "8.8.8.8").is_err());
    a.engine.set_address(to_b, "").unwrap();
    assert_eq!(a.engine.saved_address(to_b), None);

    // The fixed port refuses a device that is no longer paired.
    a.engine.set_address(to_b, "127.0.0.1").unwrap();
    b.engine.unpair(a.engine.id()).unwrap();
    let path = a.file("b", 10).0;
    a.engine.send(to_b, vec![path]).await.unwrap();
    assert!(a.wait(failed).await.contains("removed this one"));
}

/// As in the hotspot of a phone that hides its devices from each other: the
/// computer knows no address, but the phone is the gateway.
#[tokio::test(flavor = "multi_thread")]
async fn a_phone_is_found_as_the_gateway_of_its_hotspot() {
    let (mut a, mut b) = paired().await;
    let (to_b, mut stranger) = (b.engine.id(), Device::new("stranger").await);
    // A restart forgets the address from pairing.
    a.engine.stop().await;
    (a.engine, a.events) = Device::start("laptop", &a.dir).await;
    // A router that never answers, one with another device's Sharelink, and an
    // address on the internet, which must not be asked.
    let router = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
    let silent = router.local_addr().unwrap();
    let public = SocketAddr::from(([203, 0, 113, 1], 9));
    let others = vec![public, silent, stranger.address()];
    let mut packet = [0; 2000];

    // Off: nobody is asked.
    a.engine.set_gateways(vec![silent, b.address()]);
    let (path, data) = a.file("a", 1000);
    a.engine.send(to_b, vec![path]).await.unwrap();
    for _ in 0..2 {
        a.wait(|e| matches!(e, Event::Waiting { .. }).then_some(()))
            .await;
    }
    assert!(router.try_recv(&mut packet).is_err(), "it asked anyway");

    // On, but the phone is not there: neither of the others is taken for it.
    a.engine.set_gateways(others.clone());
    let on = Settings {
        lan_access: true,
        ..a.engine.settings()
    };
    a.engine.set_settings(on).unwrap();
    router.recv(&mut packet).await.unwrap();
    a.wait(|e| matches!(e, Event::Waiting { .. }).then_some(()))
        .await;

    // Now it is there. The transfer that waits finds it by itself.
    a.engine.set_gateways([others, vec![b.address()]].concat());
    b.answer_offer(true).await;
    let (_, paths) = b.wait(finished).await;
    assert!(fs::read(&paths[0]).unwrap() == data);
    a.wait(finished).await;
    assert!(stranger.events.try_recv().is_err(), "the stranger noticed");
}

/// A list that cannot be read says nothing about who is paired.
#[tokio::test(flavor = "multi_thread")]
async fn a_damaged_list_does_not_look_like_being_removed() {
    let (mut a, b) = paired().await;
    fs::write(b.dir.join("store/devices"), "nonsense").unwrap();
    let path = a.file("a", 10).0;
    a.engine.send(b.engine.id(), vec![path]).await.unwrap();
    let waiting = a.wait(|e| match e {
        Event::Failed { message, .. } => panic!("failed: {message}"),
        Event::Waiting { .. } => Some(()),
        _ => None,
    });
    waiting.await;
    assert!(!removed_us(&a, &b));
}
