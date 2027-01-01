//! Pauses by the receiver while packets get lost. In the crate itself, since
//! the devices here need addresses that `Node::start` does not give.

use crate::{
    Connection, Error, Inbound, Node, OnProgress, SourceFile, pause, receive_or_pause, send,
    transport_config,
};
use iroh::endpoint::{RecvStream, SendStream, presets};
use iroh::{Endpoint, EndpointAddr, RelayMode};
use sharelink_proto::{
    ALPN_TRANSFER, Accept, Body, ChunkRange, FEATURE_KEPT, FEATURE_PAUSED, FileEntry, Hello, Kept,
    ManifestPart, Offer, Want, control_len, decode_control, encode_control,
};
use std::net::{SocketAddr, UdpSocket};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::sync::Notify;

const MIB: usize = 1 << 20;

struct TempDir(PathBuf);

impl TempDir {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let name = format!("sharelink-pause-{}-{n}", std::process::id());
        let dir = std::env::temp_dir().join(name);
        std::fs::create_dir(&dir).unwrap();
        Self(dir)
    }

    fn file(&self, size: usize) -> SourceFile {
        let path = self.0.join("big");
        std::fs::write(&path, vec![7; size]).unwrap();
        SourceFile::new(&path).unwrap()
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// iroh looks for a direct path by itself, and would go around the relay. With
/// one device on IPv6 and the other on IPv4 there is none.
async fn node(from: &str) -> Node {
    let endpoint = Endpoint::builder(presets::Minimal)
        .relay_mode(RelayMode::Disabled)
        .transport_config(transport_config())
        .alpns(vec![ALPN_TRANSFER.to_vec()])
        .clear_ip_transports()
        .bind_addr(from.parse::<SocketAddr>().unwrap())
        .unwrap()
        .bind()
        .await
        .unwrap();
    Node {
        id: endpoint.id(),
        endpoint: Arc::new(Mutex::new(Some(endpoint))),
        discovery: None,
        name: Arc::default(),
    }
}

/// Packets from the receiver are lost until then.
type LostUntil = Arc<Mutex<Option<Instant>>>;

/// Relays packets to the receiver. Returns the address to use in its place.
fn relay(target: SocketAddr, lost: LostUntil) -> SocketAddr {
    let front = Arc::new(UdpSocket::bind("[::1]:0").unwrap());
    let back = Arc::new(UdpSocket::bind("127.0.0.1:0").unwrap());
    back.connect(target).unwrap();
    let address = front.local_addr().unwrap();
    let client: Arc<Mutex<Option<SocketAddr>>> = Arc::default();
    std::thread::spawn({
        let (front, back, client) = (front.clone(), back.clone(), client.clone());
        move || {
            let mut packet = [0; 65536];
            while let Ok((len, from)) = front.recv_from(&mut packet) {
                *client.lock().unwrap() = Some(from);
                let _ = back.send(&packet[..len]);
            }
        }
    });
    std::thread::spawn(move || {
        let mut packet = [0; 65536];
        loop {
            let Ok(len) = back.recv(&mut packet) else {
                continue;
            };
            let gone = lost.lock().unwrap().is_some_and(|t| Instant::now() < t);
            if let (false, Some(to)) = (gone, *client.lock().unwrap()) {
                let _ = front.send_to(&packet[..len], to);
            }
        }
    });
    address
}

struct Link {
    sender: Node,
    receiver: Node,
    out: Connection,
    inc: Connection,
    lost: LostUntil,
}

async fn link() -> Link {
    let (sender, receiver) = (node("[::1]:0").await, node("127.0.0.1:0").await);
    let lost = LostUntil::default();
    let address = relay(receiver.sockets()[0], lost.clone());
    let target = EndpointAddr::new(receiver.id()).with_ip_addr(address);
    let endpoint = sender.endpoint().unwrap();
    let incoming = async { receiver.accept().await.unwrap().finish().await };
    let (out, inc) = tokio::join!(endpoint.connect(target, ALPN_TRANSFER), incoming);
    let Ok(Inbound::Transfer(inc)) = inc else {
        panic!("expected a transfer");
    };
    Link {
        sender,
        receiver,
        out: out.unwrap(),
        inc,
        lost,
    }
}

fn recorded() -> (Arc<Mutex<Vec<u64>>>, OnProgress) {
    let seen: Arc<Mutex<Vec<u64>>> = Arc::default();
    let record = seen.clone();
    let on_progress = Arc::new(move |p: crate::Progress| record.lock().unwrap().push(p.file_done));
    (seen, on_progress)
}

async fn say(tx: &mut SendStream, body: Body) {
    tx.write_all(&encode_control(body).unwrap()).await.unwrap();
}

async fn hear(rx: &mut RecvStream) -> Body {
    let mut prefix = [0; 4];
    rx.read_exact(&mut prefix).await.unwrap();
    let mut bytes = vec![0; control_len(prefix).unwrap()];
    rx.read_exact(&mut bytes).await.unwrap();
    decode_control(&bytes).unwrap()
}

fn hello(features: &[&str]) -> Body {
    Body::Hello(Hello {
        features: features.iter().map(|f| (*f).into()).collect(),
        ..Hello::default()
    })
}

/// Up to 0.2.0, the sender then saw "reset by peer" and started again.
#[tokio::test(flavor = "multi_thread")]
async fn a_pause_arrives_although_its_first_packets_are_lost() {
    let (src, dst) = (TempDir::new(), TempDir::new());
    let files = [src.file(64 * MIB)];
    let link = link().await;
    let pause = Arc::new(Notify::new());
    let (at_sender, by_sender) = recorded();
    let (at_receiver, record) = recorded();
    let by_receiver: OnProgress = {
        let (pause, lost) = (pause.clone(), link.lost.clone());
        Arc::new(move |p| {
            record(p);
            if p.file_done == 8 * MIB as u64 {
                // Longer than the receiver remembers a connection it closed.
                *lost.lock().unwrap() = Some(Instant::now() + Duration::from_millis(400));
                pause.notify_one();
            }
        })
    };
    let (sent, got) = tokio::join!(
        send(&link.out, &link.sender, &files, |_| {}, by_sender),
        receive_or_pause(
            &link.inc,
            &link.receiver,
            &dst.0,
            async |_| true,
            by_receiver,
            &pause
        )
    );
    assert!(matches!(got, Err(Error::Paused)), "{got:?}");
    assert!(matches!(sent, Err(Error::Paused)), "{sent:?}");
    let stored = at_receiver.lock().unwrap().last().copied();
    assert_eq!(at_sender.lock().unwrap().last().copied(), stored);
}

/// The sender confirms by closing, even if the number makes no sense.
#[tokio::test(flavor = "multi_thread")]
async fn the_sender_confirms_a_pause() {
    for file_index in [0, 9] {
        let src = TempDir::new();
        let files = [src.file(4 * MIB)];
        let link = link().await;
        let receiver = async {
            let (mut tx, mut rx) = link.inc.accept_bi().await.unwrap();
            let Body::Hello(theirs) = hear(&mut rx).await else {
                panic!("expected a hello");
            };
            assert!(theirs.features.iter().any(|f| f == FEATURE_PAUSED));
            hear(&mut rx).await;
            hear(&mut rx).await;
            say(&mut tx, hello(&[FEATURE_KEPT, FEATURE_PAUSED])).await;
            say(&mut tx, Body::Accept(Accept {})).await;
            let ranges = vec![ChunkRange { start: 0, end: 4 }];
            say(
                &mut tx,
                Body::Want(Want {
                    file_index: 0,
                    ranges,
                }),
            )
            .await;
            let bytes = MIB as u64;
            say(&mut tx, Body::Paused(Kept { file_index, bytes })).await;
            link.inc.closed().await.to_string()
        };
        let (seen, on_progress) = recorded();
        let sending = send(&link.out, &link.sender, &files, |_| {}, on_progress);
        let (sent, why) = tokio::join!(sending, receiver);
        assert!(matches!(sent, Err(Error::Paused)), "{sent:?}");
        assert_eq!(why, "closed by peer: paused (code 5)");
        let expected: &[u64] = if file_index == 0 { &[MIB as u64] } else { &[] };
        assert_eq!(*seen.lock().unwrap(), expected);
    }
}

/// What a sender with these features hears when the receiver pauses, and how
/// long the receiver takes. The sender confirms only if it should.
async fn pause_heard_by(features: &[&str], confirm: bool) -> (Option<Body>, String, Duration) {
    let dst = TempDir::new();
    let link = link().await;
    let notice = Notify::new();
    let sender = async {
        let (mut tx, mut rx) = link.out.open_bi().await.unwrap();
        say(&mut tx, hello(features)).await;
        let size = MIB as u64;
        let offer = Offer {
            transfer_id: vec![3; 16],
            total_size: size,
            file_count: 1,
        };
        say(&mut tx, Body::Offer(offer)).await;
        let file = FileEntry {
            index: 0,
            path: "a".into(),
            size,
            modified_ms: 0,
            executable: false,
            chunk_size: MIB as u32,
        };
        say(
            &mut tx,
            Body::ManifestPart(ManifestPart { files: vec![file] }),
        )
        .await;
        for _ in 0..3 {
            hear(&mut rx).await;
        }
        let begin = Instant::now();
        notice.notify_one();
        let mut prefix = [0; 4];
        let mut heard = None;
        if rx.read_exact(&mut prefix).await.is_ok() {
            let mut bytes = vec![0; control_len(prefix).unwrap()];
            rx.read_exact(&mut bytes).await.unwrap();
            heard = Some(decode_control(&bytes).unwrap());
        }
        if confirm {
            pause(&link.out);
        }
        let why = link.out.closed().await.to_string();
        (heard, why, begin.elapsed())
    };
    let on_progress: OnProgress = Arc::new(|_| {});
    let (got, heard) = tokio::join!(
        receive_or_pause(
            &link.inc,
            &link.receiver,
            &dst.0,
            async |_| true,
            on_progress,
            &notice
        ),
        sender
    );
    assert!(matches!(got, Err(Error::Paused)), "{got:?}");
    heard
}

#[tokio::test(flavor = "multi_thread")]
async fn a_pause_is_a_message_only_for_those_who_know_it() {
    let paused = Body::Paused(Kept::default());
    let (heard, _, took) = pause_heard_by(&[FEATURE_KEPT, FEATURE_PAUSED], true).await;
    assert_eq!(heard, Some(paused.clone()));
    assert!(took < Duration::from_secs(1), "{took:?}");

    // As up to 0.2.0, which ends the transfer for an unknown message.
    let (heard, why, took) = pause_heard_by(&[FEATURE_KEPT], false).await;
    assert_eq!(heard, None);
    assert!(why.contains("closed by peer"), "{why}");
    assert!(took < Duration::from_secs(1), "{took:?}");

    // One that never confirms does not hold up the receiver for long.
    let (heard, why, took) = pause_heard_by(&[FEATURE_PAUSED], false).await;
    assert_eq!(heard, Some(paused));
    assert!(why.contains("closed by peer"), "{why}");
    assert!(took < Duration::from_secs(4), "{took:?}");
}
