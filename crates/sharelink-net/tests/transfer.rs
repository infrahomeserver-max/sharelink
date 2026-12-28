//! Transfers between two nodes over real, encrypted local connections.

use sharelink_net::{
    About, Connection, Error, Inbound, IncomingOffer, Limit, Node, OnProgress, Platform, SecretKey,
    SourceFile, answers_at, receive, receive_or_pause, send, send_or_pause, watch_link,
};
use sharelink_proto::{
    Accept, Body, ChunkHeader, ChunkRange, FileDone, FileEnd, FileEntry, Hello, ManifestPart,
    Offer, Want, control_len, decode_control, encode_control,
};
use sharelink_transfer::Layout;
use std::fs;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

const MIB: usize = 1 << 20;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("sharelink-net-{}-{n}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        Self(dir)
    }

    fn file(&self, name: &str, size: usize) -> (SourceFile, Vec<u8>) {
        let data: Vec<u8> = (0..size).map(|i| (i * 13 % 249) as u8).collect();
        let path = self.0.join(name);
        fs::write(&path, &data).unwrap();
        (SourceFile::new(&path).unwrap(), data)
    }

    fn is_empty(&self) -> bool {
        fs::read_dir(&self.0).unwrap().next().is_none()
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

async fn node() -> Node {
    Node::start(SecretKey::generate(), false).await.unwrap()
}

fn address(node: &Node) -> SocketAddr {
    let sockets = node.sockets();
    let v4 = sockets.iter().find(|s| s.is_ipv4()).unwrap();
    SocketAddr::from(([127, 0, 0, 1], v4.port()))
}

/// Connects the first node to the second, and returns both ends.
async fn link(from: &Node, to: &Node) -> (Connection, Connection) {
    let addrs = [address(to)];
    let incoming = async { to.accept().await.unwrap().finish().await };
    let (out, incoming) = tokio::join!(from.connect(to.id(), &addrs), incoming);
    // Both ends, since the one that fails first often knows only that the other gave up.
    match (out, incoming) {
        (Ok(out), Ok(Inbound::Transfer(conn))) => (out, conn),
        (Ok(_), Ok(Inbound::Pairing(_))) => panic!("expected a transfer"),
        (out, incoming) => panic!(
            "connecting: {:?}, accepting: {:?}",
            out.map(|_| "worked"),
            incoming.map(|_| "worked")
        ),
    }
}

/// Another device can have the address by now. Checking it must not disturb
/// connections to the right one, as `connect` would.
#[tokio::test]
async fn an_address_is_checked_without_disturbing_connections() {
    let (a, b, other) = (node().await, node().await, node().await);
    for listening in [b.clone(), other.clone()] {
        tokio::spawn(async move {
            while let Some(attempt) = listening.accept().await {
                tokio::spawn(async move {
                    if let Ok(Inbound::Transfer(conn)) = attempt.finish().await {
                        conn.closed().await;
                    }
                });
            }
        });
    }
    let (right, wrong) = (address(&b), address(&other));
    assert!(answers_at(b.id(), right).await);
    for _ in 0..20 {
        assert!(!answers_at(b.id(), wrong).await);
        let conn = a.connect(b.id(), &[right]).await.unwrap();
        conn.close(0_u32.into(), b"");
    }
    b.close().await;
    assert!(!answers_at(b.id(), right).await);
}

async fn yes(_: IncomingOffer) -> bool {
    true
}

fn quiet() -> OnProgress {
    Arc::new(|_| {})
}

/// A receiver whose disk is slow must be named as the reason, not the network.
#[tokio::test(flavor = "multi_thread")]
async fn a_slow_receiver_is_seen_as_the_limit() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    let files = [src.file("big", 200 * MIB).0];
    let (out, inc) = link(&a, &b).await;
    // Called after each chunk by the task that writes to the disk.
    let slow: OnProgress = Arc::new(|_| std::thread::sleep(Duration::from_millis(20)));
    let (at_sender, at_receiver) = (Mutex::new(Vec::new()), Mutex::new(Vec::new()));
    let transfer = async {
        let (sent, got) = tokio::join!(
            send(&out, &a, &files, |_| {}, quiet()),
            receive(&inc, &b, &dst.0, yes, slow)
        );
        sent.unwrap();
        got.unwrap();
    };
    tokio::select! {
        () = transfer => {}
        never = watch_link(&out, |l| at_sender.lock().unwrap().push(l.limit)) => match never {},
        never = watch_link(&inc, |l| at_receiver.lock().unwrap().push(l.limit)) => match never {},
    }
    let (at_sender, at_receiver) = (at_sender.into_inner(), at_receiver.into_inner());
    let (at_sender, at_receiver) = (at_sender.unwrap(), at_receiver.unwrap());
    assert!(at_sender.contains(&Limit::OtherDevice), "{at_sender:?}");
    assert!(at_receiver.contains(&Limit::ThisDevice), "{at_receiver:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn files_of_many_sizes_arrive_intact() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    let sizes = [0, 1, MIB, MIB + 1, 20 * MIB + 3];
    let (files, data): (Vec<_>, Vec<_>) = sizes
        .iter()
        .map(|s| src.file(&format!("{s}.bin"), *s))
        .unzip();
    let (out, inc) = link(&a, &b).await;
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, quiet())
    );
    sent.unwrap();
    let paths = got.unwrap();
    assert_eq!(paths.len(), sizes.len());
    for (path, data) in paths.iter().zip(&data) {
        assert!(fs::read(path).unwrap() == *data, "{}", path.display());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_lost_connection_resumes_where_it_stopped() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    // What already arrived is still read after a connection ends: at most 100
    // chunks that the network accepts unread, and 10 MB on the way. This is
    // more, so the file cannot be complete by then.
    const SIZE: usize = 160 * MIB;
    let (file, data) = src.file("big.bin", SIZE);
    let files = [file];

    let (out, inc) = link(&a, &b).await;
    let stored = Arc::new(AtomicU64::new(0));
    let on_progress: OnProgress = {
        let (inc, stored) = (inc.clone(), stored.clone());
        Arc::new(move |p| {
            stored.store(p.file_done, Ordering::SeqCst);
            if p.file_done >= 15 * MIB as u64 {
                inc.close(9u32.into(), b"simulated loss");
            }
        })
    };
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, on_progress)
    );
    // A close code we do not know, as from a newer version, is a lost
    // connection, so sending again is worth it.
    assert!(matches!(sent, Err(Error::Connection(_))), "{sent:?}");
    assert!(got.is_err());
    let stored = stored.load(Ordering::SeqCst);
    assert!(
        stored >= 15 * MIB as u64 && stored < SIZE as u64,
        "{stored}"
    );

    let (out, inc) = link(&a, &b).await;
    let (at_sender, by_sender) = recorded();
    let (at_receiver, by_receiver) = recorded();
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, by_sender),
        receive(&inc, &b, &dst.0, yes, by_receiver)
    );
    sent.unwrap();
    assert!(fs::read(&got.unwrap()[0]).unwrap() == data);
    // Both say at once what was kept, before anything new arrives.
    assert_eq!(at_sender.lock().unwrap().first(), Some(&stored));
    let at_receiver = at_receiver.lock().unwrap();
    assert_eq!(at_receiver.first(), Some(&stored));
    // And only the rest is received, one report for each chunk.
    let received = (at_receiver.len() - 1) * MIB;
    assert_eq!(received as u64, SIZE as u64 - stored);
}

/// Keeps every number that is reported.
fn recorded() -> (Arc<Mutex<Vec<u64>>>, OnProgress) {
    let seen = Arc::new(Mutex::new(Vec::new()));
    let adding = seen.clone();
    let on_progress = move |p: sharelink_net::Progress| adding.lock().unwrap().push(p.file_done);
    (seen, Arc::new(on_progress))
}

/// The connection ends once the whole file is here, but before the sender hears
/// of it. That also happens much earlier with a slow disk, since what already
/// arrived is still read after a connection ends.
#[tokio::test(flavor = "multi_thread")]
async fn a_file_that_arrived_as_the_connection_ended_is_not_received_again() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    let (file, data) = src.file("big.bin", 5 * MIB);
    let files = [file];

    let (out, inc) = link(&a, &b).await;
    let on_progress: OnProgress = {
        let inc = inc.clone();
        Arc::new(move |p| {
            if p.file_done == p.file_size {
                // Lets the end of the file arrive too. If it is late, the file
                // is only saved by the second attempt, which must work as well.
                std::thread::sleep(std::time::Duration::from_millis(300));
                inc.close(9u32.into(), b"simulated loss");
            }
        })
    };
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, on_progress)
    );
    assert!(sent.is_err() && got.is_err(), "{sent:?} {got:?}");

    let (out, inc) = link(&a, &b).await;
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, quiet())
    );
    sent.unwrap();
    assert!(fs::read(&got.unwrap()[0]).unwrap() == data);
    let names: Vec<_> = fs::read_dir(&dst.0)
        .unwrap()
        .map(|e| e.unwrap().file_name())
        .collect();
    assert_eq!(names, ["big.bin"]);
}

/// Pauses a 40 MiB transfer from one side after 10 MiB, then sends again.
async fn pause_and_resume(by_receiver: bool) {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    let (file, data) = src.file("big.bin", 40 * MIB);
    let files = [file];

    let (out, inc) = link(&a, &b).await;
    let pauser = if by_receiver {
        inc.clone()
    } else {
        out.clone()
    };
    let on_progress: OnProgress = Arc::new(move |p| {
        if p.file_done >= 10 * MIB as u64 {
            sharelink_net::pause(&pauser);
        }
    });
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, on_progress)
    );
    // The side that was told stops for good, and does not see a lost connection.
    let told = if by_receiver {
        sent.as_ref().err()
    } else {
        got.as_ref().err()
    };
    assert!(matches!(told, Some(Error::Paused)), "{sent:?} {got:?}");

    let (out, inc) = link(&a, &b).await;
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, quiet())
    );
    sent.unwrap();
    assert!(fs::read(&got.unwrap()[0]).unwrap() == data);
}

#[tokio::test(flavor = "multi_thread")]
async fn the_receiver_can_pause_and_sending_again_continues() {
    pause_and_resume(true).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn the_sender_can_pause_and_sending_again_continues() {
    pause_and_resume(false).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn declining_writes_nothing() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    let files = [src.file("a", 10).0];
    let (out, inc) = link(&a, &b).await;
    let no = |_: IncomingOffer| async { false };
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, no, quiet())
    );
    assert!(matches!(sent, Err(Error::Rejected(_))), "{sent:?}");
    assert!(matches!(got, Err(Error::Rejected(_))), "{got:?}");
    assert!(dst.is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn a_device_with_the_wrong_key_is_not_connected() {
    let (a, b) = (node().await, node().await);
    let expected = SecretKey::generate().public();
    let addrs = [address(&b)];
    let connect = a.connect(expected, &addrs);
    let accept = async { b.accept().await.unwrap().finish().await };
    let (out, _) = tokio::join!(connect, accept);
    assert!(matches!(out, Err(Error::Connection(_))));
}

/// Sends a message as a peer that follows no rules.
async fn say(tx: &mut iroh::endpoint::SendStream, body: Body) {
    tx.write_all(&encode_control(body).unwrap()).await.unwrap();
}

async fn hear(rx: &mut iroh::endpoint::RecvStream) -> Option<Body> {
    let mut prefix = [0; 4];
    rx.read_exact(&mut prefix).await.ok()?;
    let mut bytes = vec![0; control_len(prefix).unwrap()];
    rx.read_exact(&mut bytes).await.ok()?;
    Some(decode_control(&bytes).unwrap())
}

/// Without a name and platform, which older versions do not send.
fn old_hello() -> Hello {
    Hello {
        app_version: "0.1.0".into(),
        ..Hello::default()
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn devices_tell_each_other_about_themselves() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    a.set_name("Desk\u{202e}");
    b.set_name("Phone");
    let files = [src.file("a", 10).0];
    let (out, inc) = link(&a, &b).await;
    let (of_a, of_b) = (Mutex::new(None), Mutex::new(None));
    let decide = async |offer: IncomingOffer| {
        *of_a.lock().unwrap() = Some(offer.about);
        true
    };
    let on_about = |about| *of_b.lock().unwrap() = Some(about);
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, on_about, quiet()),
        receive(&inc, &b, &dst.0, decide, quiet())
    );
    sent.unwrap();
    got.unwrap();
    for (about, name) in [(of_a, "Desk"), (of_b, "Phone")] {
        let expected = About {
            name: Some(name.into()),
            platform: Platform::this_device(),
            version: Some(sharelink_net::VERSION.into()),
        };
        assert_eq!(about.into_inner().unwrap(), Some(expected));
    }
}

/// Up to 0.1.5, any unknown message ends the transfer. An older sender must
/// therefore never be told how much is stored, however long it takes.
#[tokio::test(flavor = "multi_thread")]
async fn an_older_sender_gets_no_message_it_does_not_know() {
    const CHUNKS: u64 = 4;
    let dst = TempDir::new();
    let (a, b) = (node().await, node().await);
    let (out, inc) = link(&a, &b).await;
    let data = vec![7; MIB];
    let layout = Layout::for_size(CHUNKS * MIB as u64);
    let older = async {
        let (mut tx, mut rx) = out.open_bi().await.unwrap();
        // The same as `offer`, but with no features at all, as 0.1.5 sends it.
        say(&mut tx, Body::Hello(old_hello())).await;
        let size = layout.size();
        say(
            &mut tx,
            Body::Offer(Offer {
                transfer_id: vec![3; 16],
                total_size: size,
                file_count: 1,
            }),
        )
        .await;
        let files = vec![entry("old", size)];
        say(&mut tx, Body::ManifestPart(ManifestPart { files })).await;
        assert!(matches!(hear(&mut rx).await, Some(Body::Hello(_))));
        assert!(matches!(hear(&mut rx).await, Some(Body::Accept(_))));
        assert!(matches!(hear(&mut rx).await, Some(Body::Want(_))));
        let mut hashes = Vec::new();
        for index in 0..CHUNKS {
            let hash = layout.hash_chunk(index, &data);
            hashes.push(hash);
            let header = ChunkHeader {
                transfer_id: [3; 16],
                file_index: 0,
                chunk_index: index,
                len: MIB as u32,
                hash,
            };
            let mut stream = out.open_uni().await.unwrap();
            stream.write_all(&header.encode()).await.unwrap();
            stream.write_all(&data).await.unwrap();
            stream.finish().unwrap();
            // Longer than a newer sender waits for news.
            tokio::time::sleep(Duration::from_millis(400)).await;
        }
        let hash = layout.file_hash(&hashes).unwrap().to_vec();
        let end = FileEnd {
            file_index: 0,
            hash,
        };
        say(&mut tx, Body::FileEnd(end)).await;
        // The very next message, so there was nothing in between.
        let done = hear(&mut rx).await;
        assert_eq!(done, Some(Body::FileDone(FileDone::default())));
        out.close(0u32.into(), b"done");
    };
    // Nor is it ever asked to continue.
    let decide = async |offer: IncomingOffer| !offer.can_continue;
    let (got, ()) = tokio::join!(receive(&inc, &b, &dst.0, decide, quiet()), older);
    let expected = data.repeat(CHUNKS as usize);
    assert!(fs::read(&got.unwrap()[0]).unwrap() == expected);
}

/// A newer sender hears nothing about stored bytes from an older receiver, and
/// counts what it hands over, as it did before.
#[tokio::test(flavor = "multi_thread")]
async fn files_can_be_sent_to_an_older_version_with_progress() {
    let src = TempDir::new();
    let (a, b) = (node().await, node().await);
    let files = [src.file("a", 3 * MIB).0];
    let (out, inc) = link(&a, &b).await;
    let older = async {
        let (mut tx, mut rx) = inc.accept_bi().await.unwrap();
        for _ in 0..3 {
            hear(&mut rx).await.unwrap();
        }
        say(&mut tx, Body::Hello(old_hello())).await;
        say(&mut tx, Body::Accept(Accept {})).await;
        let ranges = vec![ChunkRange { start: 0, end: 3 }];
        let want = Want {
            file_index: 0,
            ranges,
        };
        say(&mut tx, Body::Want(want)).await;
        for _ in 0..3 {
            let mut stream = inc.accept_uni().await.unwrap();
            stream.read_to_end(2 * MIB).await.unwrap();
        }
        assert!(matches!(hear(&mut rx).await, Some(Body::FileEnd(_))));
        say(&mut tx, Body::FileDone(FileDone::default())).await;
        inc.closed().await;
    };
    let (seen, on_progress) = recorded();
    let (sent, ()) = tokio::join!(send(&out, &a, &files, |_| {}, on_progress), older);
    sent.unwrap();
    let mib = MIB as u64;
    assert_eq!(*seen.lock().unwrap(), [mib, 2 * mib, 3 * mib]);
}

/// The sender must hear of the pause first. If it saw that its chunks are no
/// longer taken, it would connect again and undo the pause, as 0.1.5 does.
#[tokio::test(flavor = "multi_thread")]
async fn a_pause_comes_before_the_chunks_are_dropped() {
    let dst = TempDir::new();
    let (a, b) = (node().await, node().await);
    let (out, inc) = link(&a, &b).await;
    let pause = tokio::sync::Notify::new();
    let data = vec![7; MIB];
    let layout = Layout::for_size(MIB as u64);
    let older = async {
        let (mut tx, mut rx) = out.open_bi().await.unwrap();
        say(&mut tx, Body::Hello(old_hello())).await;
        let offer = Offer {
            transfer_id: vec![3; 16],
            total_size: layout.size(),
            file_count: 1,
        };
        say(&mut tx, Body::Offer(offer)).await;
        let files = vec![entry("old", layout.size())];
        say(&mut tx, Body::ManifestPart(ManifestPart { files })).await;
        for _ in 0..3 {
            hear(&mut rx).await.unwrap();
        }
        let header = ChunkHeader {
            transfer_id: [3; 16],
            file_index: 0,
            chunk_index: 0,
            len: MIB as u32,
            hash: layout.hash_chunk(0, &data),
        };
        let mut stream = out.open_uni().await.unwrap();
        stream.write_all(&header.encode()).await.unwrap();
        stream.write_all(&data[..MIB / 2]).await.unwrap();
        // Until the receiver has begun to read it.
        tokio::time::sleep(Duration::from_millis(300)).await;
        pause.notify_one();
        let ended = stream.stopped().await;
        assert!(ended.is_err(), "it was dropped first: {ended:?}");
        out.close_reason().unwrap().to_string()
    };
    let (got, why) = tokio::join!(
        receive_or_pause(&inc, &b, &dst.0, yes, quiet(), &pause),
        older
    );
    assert!(matches!(got, Err(Error::Paused)), "{got:?}");
    assert_eq!(why, "closed by peer: 5");
}

/// The sender must show what the receiver has stored, not what it handed over.
#[tokio::test(flavor = "multi_thread")]
async fn a_pause_by_the_receiver_gives_both_sides_the_same_number() {
    pause_with_equal_numbers(false).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pause_by_the_sender_gives_both_sides_the_same_number() {
    pause_with_equal_numbers(true).await;
}

async fn pause_with_equal_numbers(sender: bool) {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    let files = [src.file("big", 160 * MIB).0];
    let (out, inc) = link(&a, &b).await;
    let pause = Arc::new(tokio::sync::Notify::new());
    let (at_sender, by_sender) = recorded();
    let (at_receiver, record) = recorded();
    let by_receiver: OnProgress = {
        let pause = pause.clone();
        Arc::new(move |p| {
            record(p);
            if p.file_done == 20 * MIB as u64 {
                pause.notify_one();
            }
        })
    };
    let never = tokio::sync::Notify::new();
    let (here, there) = if sender {
        (&*pause, &never)
    } else {
        (&never, &*pause)
    };
    let (sent, got) = tokio::join!(
        send_or_pause(&out, &a, &files, |_| {}, by_sender, here),
        receive_or_pause(&inc, &b, &dst.0, yes, by_receiver, there)
    );
    assert!(matches!(sent, Err(Error::Paused)), "{sent:?}");
    assert!(matches!(got, Err(Error::Paused)), "{got:?}");
    let stored = *at_receiver.lock().unwrap().last().unwrap();
    assert!(stored < 160 * MIB as u64);
    assert_eq!(at_sender.lock().unwrap().last(), Some(&stored));

    // It really has them: only the rest is asked for.
    let (out, inc) = link(&a, &b).await;
    let (again, by_receiver) = recorded();
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, by_receiver)
    );
    sent.unwrap();
    got.unwrap();
    assert_eq!(again.lock().unwrap().first(), Some(&stored));
}

/// The other direction, from an older sender, is above, and part of the tests
/// with `offer` below.
#[tokio::test(flavor = "multi_thread")]
async fn files_can_be_sent_to_an_older_version() {
    let src = TempDir::new();
    let (a, b) = (node().await, node().await);
    a.set_name("Desk");
    let files = [src.file("empty", 0).0];
    let (out, inc) = link(&a, &b).await;
    let about = Mutex::new(None);
    let on_about = |a| *about.lock().unwrap() = Some(a);
    let older = async {
        let (mut tx, mut rx) = inc.accept_bi().await.unwrap();
        assert!(matches!(hear(&mut rx).await, Some(Body::Hello(_))));
        assert!(matches!(hear(&mut rx).await, Some(Body::Offer(_))));
        assert!(matches!(hear(&mut rx).await, Some(Body::ManifestPart(_))));
        say(&mut tx, Body::Hello(old_hello())).await;
        say(&mut tx, Body::Accept(Accept {})).await;
        say(&mut tx, Body::Want(Want::default())).await;
        assert!(matches!(hear(&mut rx).await, Some(Body::FileEnd(_))));
        say(&mut tx, Body::FileDone(FileDone::default())).await;
        inc.closed().await;
    };
    let (sent, ()) = tokio::join!(send(&out, &a, &files, on_about, quiet()), older);
    sent.unwrap();
    let expected = About {
        version: Some("0.1.0".into()),
        ..About::default()
    };
    assert_eq!(about.into_inner().unwrap(), Some(expected));
}

async fn offer(tx: &mut iroh::endpoint::SendStream, path: &str, size: u64, claimed: u64) {
    let hello = Hello {
        minor: 7,
        features: vec!["from-the-future".into()],
        ..old_hello()
    };
    say(tx, Body::Hello(hello)).await;
    let offer = Offer {
        transfer_id: vec![3; 16],
        total_size: claimed,
        file_count: 1,
    };
    say(tx, Body::Offer(offer)).await;
    let files = vec![entry(path, size)];
    say(tx, Body::ManifestPart(ManifestPart { files })).await;
}

fn entry(path: &str, size: u64) -> FileEntry {
    FileEntry {
        index: 0,
        path: path.into(),
        size,
        modified_ms: 0,
        executable: false,
        chunk_size: MIB as u32,
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn hostile_offers_are_refused_before_the_user_is_asked() {
    for (path, size, claimed) in [
        ("../escape", 5, 5),
        ("/etc/passwd", 5, 5),
        ("a/../../b", 5, 5),
        ("", 5, 5),
        ("ok", 5, 6),
        ("ok", u64::MAX, u64::MAX),
        ("ok", 1 << 62, 1 << 62),
    ] {
        let dst = TempDir::new();
        let (a, b) = (node().await, node().await);
        let (out, inc) = link(&a, &b).await;
        let asked = AtomicBool::new(false);
        let decide = |_: IncomingOffer| async {
            asked.store(true, Ordering::SeqCst);
            true
        };
        let attack = async {
            let (mut tx, _rx) = out.open_bi().await.unwrap();
            offer(&mut tx, path, size, claimed).await;
            out.closed().await;
        };
        let (got, ()) = tokio::join!(receive(&inc, &b, &dst.0, decide, quiet()), attack);
        assert!(got.is_err(), "{path:?}");
        assert!(!asked.load(Ordering::SeqCst), "{path:?}");
        assert!(dst.is_empty());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_damaged_chunk_is_asked_for_again() {
    let dst = TempDir::new();
    let (a, b) = (node().await, node().await);
    let (out, inc) = link(&a, &b).await;
    let data: Vec<u8> = (0..2 * MIB + 9).map(|i| (i % 241) as u8).collect();
    let layout = Layout::from_peer(data.len() as u64, MIB as u32).unwrap();
    let requests = Mutex::new(Vec::new());

    let sender = async {
        let (mut tx, mut rx) = out.open_bi().await.unwrap();
        let size = data.len() as u64;
        offer(&mut tx, "file", size, size).await;
        while let Some(body) = hear(&mut rx).await {
            let Body::Want(want) = body else {
                if let Body::FileDone(done) = body {
                    assert_eq!(done.error, "");
                    out.close(0u32.into(), b"");
                }
                continue;
            };
            let first = requests.lock().unwrap().is_empty();
            let wanted: Vec<u64> = want.ranges.iter().flat_map(|r| r.start..r.end).collect();
            requests.lock().unwrap().push(wanted.clone());
            for index in wanted {
                let at = index as usize * MIB;
                let mut chunk = data[at..data.len().min(at + MIB)].to_vec();
                let header = ChunkHeader {
                    transfer_id: [3; 16],
                    file_index: 0,
                    chunk_index: index,
                    len: chunk.len() as u32,
                    hash: layout.hash_chunk(index, &chunk),
                };
                if first && index == 1 {
                    chunk[77] ^= 1;
                }
                let mut stream = out.open_uni().await.unwrap();
                stream.write_all(&header.encode()).await.unwrap();
                stream.write_all(&chunk).await.unwrap();
                stream.finish().unwrap();
            }
            let hash = blake3::hash(&data).as_bytes().to_vec();
            say(
                &mut tx,
                Body::FileEnd(FileEnd {
                    file_index: 0,
                    hash,
                }),
            )
            .await;
        }
    };
    let (got, ()) = tokio::join!(receive(&inc, &b, &dst.0, yes, quiet()), sender);
    assert!(fs::read(&got.unwrap()[0]).unwrap() == data);
    assert_eq!(*requests.lock().unwrap(), [vec![0, 1, 2], vec![1]]);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_folder_arrives_with_its_structure() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let root = src.0.join("photos");
    fs::create_dir_all(root.join("2026/may")).unwrap();
    fs::write(root.join("a.txt"), "a").unwrap();
    fs::write(root.join("2026/may/b.txt"), "b").unwrap();
    #[cfg(unix)]
    std::os::unix::fs::symlink("/etc/passwd", root.join("link")).unwrap();

    let (files, skipped) = SourceFile::collect(&root).unwrap();
    assert_eq!(files.len(), 2);
    assert_eq!(skipped.len(), usize::from(cfg!(unix)));
    let (a, b) = (node().await, node().await);
    let (out, inc) = link(&a, &b).await;
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, quiet())
    );
    sent.unwrap();
    got.unwrap();
    assert_eq!(fs::read(dst.0.join("photos/a.txt")).unwrap(), b"a");
    assert_eq!(fs::read(dst.0.join("photos/2026/may/b.txt")).unwrap(), b"b");
}

#[tokio::test(flavor = "multi_thread")]
async fn sending_again_replaces_a_connection_that_hangs() {
    let dst = TempDir::new();
    let (a, b) = (node().await, node().await);
    let data = b"hello";

    // The first sender starts, then stays connected without sending anything.
    let (hung, hung_in) = link(&a, &b).await;
    let (folder, me) = (dst.0.clone(), b.clone());
    let first = tokio::spawn(async move {
        let got = receive(&hung_in, &me, &folder, yes, quiet()).await;
        got.map(|_| ())
    });
    let (mut hung_tx, mut hung_rx) = hung.open_bi().await.unwrap();
    offer(&mut hung_tx, "file", 5, 5).await;
    while !matches!(hear(&mut hung_rx).await, Some(Body::Want(_))) {}

    let (out, inc) = link(&a, &b).await;
    let sender = async {
        let (mut tx, mut rx) = out.open_bi().await.unwrap();
        offer(&mut tx, "file", 5, 5).await;
        while !matches!(hear(&mut rx).await, Some(Body::Want(_))) {}
        let hash = *blake3::hash(data).as_bytes();
        let header = ChunkHeader {
            transfer_id: [3; 16],
            file_index: 0,
            chunk_index: 0,
            len: 5,
            hash,
        };
        let mut stream = out.open_uni().await.unwrap();
        stream.write_all(&header.encode()).await.unwrap();
        stream.write_all(data).await.unwrap();
        stream.finish().unwrap();
        let hash = hash.to_vec();
        say(
            &mut tx,
            Body::FileEnd(FileEnd {
                file_index: 0,
                hash,
            }),
        )
        .await;
        assert!(matches!(hear(&mut rx).await, Some(Body::FileDone(_))));
        out.close(0u32.into(), b"");
    };
    let both = async { tokio::join!(receive(&inc, &b, &dst.0, yes, quiet()), sender) };
    let limit = std::time::Duration::from_secs(5);
    let (got, ()) = tokio::time::timeout(limit, both).await.expect("too slow");
    assert_eq!(fs::read(&got.unwrap()[0]).unwrap(), data);
    assert!(first.await.unwrap().is_err());
}

/// The message that closes the connection can be lost, for example when the
/// sender's Wi-Fi goes off. The files are in place, so the user must not wait.
#[tokio::test(flavor = "multi_thread")]
async fn receiving_ends_even_if_the_sender_never_hangs_up() {
    let dst = TempDir::new();
    let (a, b) = (node().await, node().await);
    let (out, inc) = link(&a, &b).await;
    let sender = async {
        let (mut tx, mut rx) = out.open_bi().await.unwrap();
        offer(&mut tx, "empty", 0, 0).await;
        while !matches!(hear(&mut rx).await, Some(Body::Want(_))) {}
        let hash = blake3::hash(b"").as_bytes().to_vec();
        let end = FileEnd {
            file_index: 0,
            hash,
        };
        say(&mut tx, Body::FileEnd(end)).await;
        assert!(matches!(hear(&mut rx).await, Some(Body::FileDone(_))));
        (tx, rx)
    };
    let both = async { tokio::join!(receive(&inc, &b, &dst.0, yes, quiet()), sender) };
    // Far less than the 30 seconds after which a silent connection ends.
    let limit = std::time::Duration::from_secs(5);
    let (got, _streams) = tokio::time::timeout(limit, both).await.expect("too slow");
    assert_eq!(got.unwrap(), [dst.0.join("empty")]);
    assert!(out.close_reason().is_none(), "still connected");
}

/// Small files are saved in the background. An attempt that ends meanwhile, or
/// is dropped, must not make the next one receive them a second time.
#[tokio::test(flavor = "multi_thread")]
async fn small_files_still_being_saved_are_not_received_again() {
    const COUNT: usize = 300;
    for drop_receiver in [false, true] {
        let (src, dst) = (TempDir::new(), TempDir::new());
        let (a, b) = (node().await, node().await);
        let names: Vec<String> = (0..COUNT).map(|i| format!("{i:03}")).collect();
        let files: Vec<_> = names.iter().map(|n| src.file(n, 5000).0).collect();

        let (out, inc) = link(&a, &b).await;
        let stop = Arc::new(tokio::sync::Notify::new());
        let on_progress: OnProgress = {
            let (inc, stop) = (inc.clone(), stop.clone());
            Arc::new(move |p| {
                if p.file_index == 150 {
                    match drop_receiver {
                        true => stop.notify_one(),
                        false => inc.close(9u32.into(), b"simulated loss"),
                    }
                }
            })
        };
        let receiver = async {
            tokio::select! {
                got = receive(&inc, &b, &dst.0, yes, on_progress) => assert!(got.is_err()),
                () = stop.notified() => {}
            }
            inc.close(9u32.into(), b"simulated loss");
        };
        let (sent, ()) = tokio::join!(send(&out, &a, &files, |_| {}, quiet()), receiver);
        assert!(sent.is_err());

        let (out, inc) = link(&a, &b).await;
        let (sent, got) = tokio::join!(
            send(&out, &a, &files, |_| {}, quiet()),
            receive(&inc, &b, &dst.0, yes, quiet())
        );
        sent.unwrap();
        let expected: Vec<PathBuf> = names.iter().map(|n| dst.0.join(n)).collect();
        assert_eq!(got.unwrap(), expected);
        // Nothing else either: no copies, and no temporary files.
        assert_eq!(fs::read_dir(&dst.0).unwrap().count(), COUNT);
    }
}

/// A sender hears about a small file before it is saved. If saving then fails,
/// it must not be told that the transfer succeeded.
#[tokio::test(flavor = "multi_thread")]
async fn a_small_file_that_cannot_be_saved_fails_the_transfer() {
    let dst = TempDir::new();
    let (a, b) = (node().await, node().await);
    let (out, inc) = link(&a, &b).await;
    let data = b"hello";
    let hash = *blake3::hash(data).as_bytes();

    let sender = async {
        let (mut tx, mut rx) = out.open_bi().await.unwrap();
        say(&mut tx, Body::Hello(old_hello())).await;
        let offer = Offer {
            transfer_id: vec![3; 16],
            total_size: 10,
            file_count: 2,
        };
        say(&mut tx, Body::Offer(offer)).await;
        let files = ["a", "b"].iter().zip(0..).map(|(path, index)| FileEntry {
            index,
            path: (*path).into(),
            size: 5,
            modified_ms: 0,
            executable: false,
            chunk_size: MIB as u32,
        });
        let files = files.collect();
        say(&mut tx, Body::ManifestPart(ManifestPart { files })).await;

        let mut answers = Vec::new();
        while let Some(body) = hear(&mut rx).await {
            let file_index = match body {
                Body::Want(want) => want.file_index,
                Body::FileDone(done) => {
                    answers.push((done.file_index, done.error.is_empty()));
                    continue;
                }
                _ => continue,
            };
            if file_index == 0 {
                // Its data disappears before it can be moved into place.
                for entry in fs::read_dir(&dst.0).unwrap() {
                    let path = entry.unwrap().path();
                    if path.extension().is_some_and(|e| e == "part") {
                        fs::remove_file(path).unwrap();
                    }
                }
            }
            let header = ChunkHeader {
                transfer_id: [3; 16],
                file_index,
                chunk_index: 0,
                len: 5,
                hash,
            };
            let mut stream = out.open_uni().await.unwrap();
            stream.write_all(&header.encode()).await.unwrap();
            stream.write_all(data).await.unwrap();
            stream.finish().unwrap();
            let hash = hash.to_vec();
            say(&mut tx, Body::FileEnd(FileEnd { file_index, hash })).await;
        }
        answers
    };
    let (got, answers) = tokio::join!(receive(&inc, &b, &dst.0, yes, quiet()), sender);
    assert!(got.is_err());
    // The last answer decides whether the sender reports success.
    assert!(!answers.contains(&(1, true)), "{answers:?}");
    assert!(!dst.0.join("a").exists());
}

#[tokio::test(flavor = "multi_thread")]
async fn files_that_arrived_are_not_received_again() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let (a, b) = (node().await, node().await);
    let files = [src.file("a", 10).0, src.file("b", 30 * MIB).0];
    let (out, inc) = link(&a, &b).await;
    let on_progress: OnProgress = {
        let inc = inc.clone();
        Arc::new(move |p| {
            if p.file_index == 1 {
                inc.close(9u32.into(), b"simulated loss");
            }
        })
    };
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, on_progress)
    );
    assert!(sent.is_err() && got.is_err());

    let (out, inc) = link(&a, &b).await;
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&inc, &b, &dst.0, yes, quiet())
    );
    sent.unwrap();
    got.unwrap();
    let mut names: Vec<_> = fs::read_dir(&dst.0)
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort();
    assert_eq!(names, ["a", "b"]);
}
