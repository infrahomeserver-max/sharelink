//! Measures each stage of a transfer by itself, to find the slowest one.
//! Usage: bash scripts/stages.sh [folder on the disk to test]
//!
//! The simulated link is a small UDP relay in this program, with a fixed
//! speed, delay, queue and random loss. It only resembles Wi-Fi: real radios
//! lose packets in bursts and change speed all the time.

use iroh::endpoint::{QuicTransportConfig, presets};
use iroh::{Endpoint, EndpointAddr, RelayMode};
use sharelink_net::{
    Connection, Inbound, IncomingOffer, Node, OnProgress, SecretKey, SourceFile, peer_addresses,
    receive, send, transport_config,
};
use sharelink_transfer::{FileMeta, Layout, PartialFile};
use std::collections::VecDeque;
use std::error::Error;
use std::fs::{self, File};
use std::io::{Read, Write};
use std::net::{SocketAddr, UdpSocket};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, PoisonError};
use std::time::{Duration, Instant};
use tokio::task::JoinSet;

type Result<T> = std::result::Result<T, Box<dyn Error + Send + Sync>>;

const ALPN: &[u8] = b"sharelink-stages";
const MIB: usize = 1 << 20;
const SIZE: usize = 512 * MIB;
/// How long to send over a simulated link.
const LINK_TIME: Duration = Duration::from_secs(3);
/// The same for a slow link, where it takes longer to get up to speed.
const SLOW_TIME: Duration = Duration::from_secs(15);

/// A network between two devices, the same in both directions.
#[derive(Clone, Copy)]
struct Link {
    /// Bytes per second.
    speed: f64,
    /// One way.
    delay: Duration,
    /// Share of packets lost at random.
    loss: f64,
    /// How long a packet may wait before it is dropped, as in a router.
    queue: Duration,
    /// The radio delivers nothing during the second time, once in every first
    /// one. What arrives meanwhile is kept, and delivered together afterwards.
    pauses: Option<(Duration, Duration)>,
}

/// When a packet gets through that would arrive at `due` without pauses.
fn after_pause(due: Instant, begin: Instant, pauses: Option<(Duration, Duration)>) -> Instant {
    let Some((every, pause)) = pauses else {
        return due;
    };
    let since = due.saturating_duration_since(begin).as_nanos() % every.as_nanos();
    let since = Duration::from_nanos(since as u64);
    due + pause.saturating_sub(since)
}

type Queue = Arc<(Mutex<VecDeque<(Instant, Vec<u8>)>>, Condvar)>;

/// When the link is free again, and the state of the random numbers. One for
/// each direction. Connections with the same one share the link.
type Usage = [Arc<Mutex<(Instant, u64)>>; 2];

fn unused() -> Usage {
    [1, 2].map(|seed| Arc::new(Mutex::new((Instant::now(), seed))))
}

/// Relays packets between a device and `target`. Returns the address to use
/// in place of `target`. Runs until the program ends.
fn relay(link: Link, usage: Usage, target: SocketAddr) -> Result<SocketAddr> {
    let [there_usage, back_usage] = usage;
    let front = Arc::new(UdpSocket::bind("[::1]:0")?);
    let back = Arc::new(UdpSocket::bind("127.0.0.1:0")?);
    back.connect(target)?;
    let address = front.local_addr()?;
    let client: Arc<Mutex<Option<SocketAddr>>> = Arc::default();

    let there = one_way(link, there_usage, {
        let back = back.clone();
        move |packet| drop(back.send(packet))
    });
    std::thread::spawn({
        let (front, client) = (front.clone(), client.clone());
        move || {
            let mut packet = [0; 65536];
            while let Ok((len, from)) = front.recv_from(&mut packet) {
                *client.lock().unwrap_or_else(PoisonError::into_inner) = Some(from);
                there(&packet[..len]);
            }
        }
    });
    let back_again = one_way(link, back_usage, move |packet| {
        let to = *client.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(to) = to {
            let _ = front.send_to(packet, to);
        }
    });
    std::thread::spawn(move || {
        let mut packet = [0; 65536];
        loop {
            // An error only says that the target is not there yet, or gone.
            if let Ok(len) = back.recv(&mut packet) {
                back_again(&packet[..len]);
            }
        }
    });
    Ok(address)
}

/// Returns a function that delivers packets late, or not at all.
fn one_way(
    link: Link,
    usage: Arc<Mutex<(Instant, u64)>>,
    deliver: impl Fn(&[u8]) + Send + 'static,
) -> impl Fn(&[u8]) + Send {
    let queue: Queue = Arc::default();
    let begin = Instant::now();
    std::thread::spawn({
        let queue = queue.clone();
        move || {
            loop {
                let (packets, arrived) = &*queue;
                let mut packets = packets.lock().unwrap_or_else(PoisonError::into_inner);
                let (due, packet) = loop {
                    match packets.pop_front() {
                        Some(next) => break next,
                        None => {
                            packets = arrived
                                .wait(packets)
                                .unwrap_or_else(PoisonError::into_inner);
                        }
                    }
                };
                drop(packets);
                std::thread::sleep(due.saturating_duration_since(Instant::now()));
                deliver(&packet);
            }
        }
    });
    move |packet| {
        let mut usage = usage.lock().unwrap_or_else(PoisonError::into_inner);
        let (free, random) = &mut *usage;
        // Xorshift, which is random enough and gives the same losses each time.
        *random ^= *random << 13;
        *random ^= *random >> 7;
        *random ^= *random << 17;
        let now = Instant::now();
        let start = (*free).max(now);
        let lost = (*random % 1_000_000) as f64 / 1e6 < link.loss;
        if lost || start - now > link.queue {
            return;
        }
        *free = start + Duration::from_secs_f64(packet.len() as f64 / link.speed);
        let (packets, arrived) = &*queue;
        let mut packets = packets.lock().unwrap_or_else(PoisonError::into_inner);
        let due = after_pause(*free + link.delay, begin, link.pauses);
        packets.push_back((due, packet.to_vec()));
        arrived.notify_one();
    }
}

fn row(name: &str, bytes: usize, time: Duration) {
    let speed = bytes as f64 / 1e6 / time.as_secs_f64();
    println!("{name:<58} {speed:>8.0} MB/s");
}

/// Times each piece of work on one processor.
fn local_stages(disk: &Path) -> Result<()> {
    let layout = Layout::for_size(SIZE as u64);
    let source = disk.join("source");
    // Not all zeros, which some disks compress.
    let mut block = vec![0; MIB];
    let mut hasher = blake3::Hasher::new();
    hasher.update(b"stages");
    hasher.finalize_xof().fill(&mut block);

    let mut file = File::create(&source)?;
    let begin = Instant::now();
    for _ in 0..SIZE / MIB {
        file.write_all(&block)?;
    }
    row("write 1 MiB blocks, not flushed", SIZE, begin.elapsed());
    let begin = Instant::now();
    file.sync_all()?;
    row("flush once at the end (fsync)", SIZE, begin.elapsed());

    let mut file = File::open(&source)?;
    let begin = Instant::now();
    while file.read(&mut block)? > 0 {}
    row("read, from the system's cache", SIZE, begin.elapsed());

    let begin = Instant::now();
    let hashes: Vec<_> = (0..layout.chunk_count())
        .map(|i| layout.hash_chunk(i, &block))
        .collect();
    row("BLAKE3 of each chunk", SIZE, begin.elapsed());

    let mut journal = File::create(disk.join("journal"))?;
    let begin = Instant::now();
    for hash in &hashes {
        let mut record = [0; 44];
        record[8..40].copy_from_slice(hash);
        let sum = blake3::hash(&record[..40]);
        record[40..].copy_from_slice(&sum.as_bytes()[..4]);
        journal.write_all(&record)?;
    }
    row(
        "journal: 44 bytes per chunk, not flushed",
        SIZE,
        begin.elapsed(),
    );

    let meta = FileMeta {
        peer: [1; 32],
        transfer_id: [2; 16],
        file_index: 0,
        path: "stored".into(),
        modified_ms: 0,
        layout,
    };
    let mut part = PartialFile::open(disk, &meta)?;
    let begin = Instant::now();
    for (i, hash) in hashes.iter().enumerate() {
        part.write_chunk(i as u64, hash, &block)?;
    }
    row(
        "receiver: BLAKE3, write and journal together",
        SIZE,
        begin.elapsed(),
    );
    let checked = part.check(&layout.file_hash(&hashes)?)?;
    let begin = Instant::now();
    fs::remove_file(checked.save()?)?;
    row(
        "receiver: final flush, rename and cleanup",
        SIZE,
        begin.elapsed(),
    );
    Ok(())
}

/// Connects two devices, over a simulated link if there is one.
async fn connect(
    link: Option<(Link, Usage)>,
    ours: bool,
) -> Result<(Endpoint, Endpoint, Connection, Connection)> {
    let simulated = link.is_some();
    // iroh looks for a direct path by itself, and would go around the relay.
    // With one device on IPv6 and the other on IPv4 there is none.
    let from = if simulated { "[::1]:0" } else { "127.0.0.1:0" };
    let a = endpoint(from, ours).await?;
    let b = endpoint("127.0.0.1:0", ours).await?;
    let mut address = *b.bound_sockets().first().ok_or("no address")?;
    if let Some((link, usage)) = link {
        address = relay(link, usage, address)?;
    }
    let target = EndpointAddr::new(b.id()).with_ip_addr(address);
    let accept = async {
        let attempt = b.accept().await.ok_or("closed")?;
        Ok::<_, Box<dyn Error + Send + Sync>>(attempt.await?)
    };
    let (out, incoming) = tokio::join!(a.connect(target, ALPN), accept);
    let (out, incoming) = (out?, incoming?);
    if simulated && peer_addresses(&out) != [address] {
        return Err("the simulated link was not used".into());
    }
    Ok((a, b, out, incoming))
}

/// With the same settings as `Node::start`, or iroh's own for comparison, but
/// only on one address.
async fn endpoint(address: &str, ours: bool) -> Result<Endpoint> {
    let config = match ours {
        true => transport_config(),
        false => QuicTransportConfig::default(),
    };
    let builder = Endpoint::builder(presets::Minimal)
        .transport_config(config)
        .relay_mode(RelayMode::Disabled)
        .alpns(vec![ALPN.to_vec()])
        .clear_ip_transports()
        .bind_addr(address)?;
    Ok(builder.bind().await?)
}

fn describe(conn: &Connection) {
    let stats = conn.stats();
    let paths = conn.paths();
    for path in paths.iter() {
        let path = path.stats();
        println!(
            "    round trip {:.1} ms, window {} kB, losses at {} times",
            path.rtt.as_secs_f64() * 1e3,
            path.cwnd / 1000,
            path.congestion_events
        );
    }
    println!(
        "    {} of {} packets counted as lost",
        stats.lost_packets, stats.sent_packets
    );
}

/// Sends chunks from memory the way a transfer does, 8 at a time, without
/// hashing or files. Stops after `limit` bytes or `time`.
async fn network(
    link: Option<(Link, Usage)>,
    ours: bool,
    limit: usize,
    time: Duration,
) -> Result<(usize, Duration)> {
    let (_a, _b, out, incoming) = connect(link, ours).await?;
    let received = Arc::new(AtomicU64::new(0));
    let reader = tokio::spawn({
        let received = received.clone();
        async move {
            let mut streams = JoinSet::new();
            while let Ok(mut stream) = incoming.accept_uni().await {
                let received = received.clone();
                streams.spawn(async move {
                    let mut data = vec![0; MIB];
                    if stream.read_exact(&mut data).await.is_ok() {
                        received.fetch_add(MIB as u64, Ordering::Relaxed);
                    }
                });
                while streams.try_join_next().is_some() {}
            }
        }
    });
    let begin = Instant::now();
    let mut streams = JoinSet::new();
    let mut sent = 0;
    while sent < limit && begin.elapsed() < time {
        if streams.len() >= 8 {
            streams.join_next().await;
        }
        let conn = out.clone();
        sent += MIB;
        streams.spawn(async move {
            let mut stream = conn.open_uni().await?;
            stream.write_chunk(vec![7; MIB].into()).await?;
            stream.finish()?;
            // Until all of it is acknowledged.
            stream.stopped().await?;
            Ok::<(), Box<dyn Error + Send + Sync>>(())
        });
    }
    while streams.join_next().await.is_some() {}
    let took = begin.elapsed();
    describe(&out);
    out.close(0u32.into(), b"done");
    reader.await?;
    Ok((received.load(Ordering::Relaxed) as usize, took))
}

async fn whole_transfer(source: &Path, folder: &Path) -> Result<Duration> {
    let a = Node::start(SecretKey::generate(), false).await?;
    let b = Node::start(SecretKey::generate(), false).await?;
    let port = b.sockets().iter().find(|s| s.is_ipv4()).map(|s| s.port());
    let address = [SocketAddr::from((
        [127, 0, 0, 1],
        port.ok_or("no address")?,
    ))];
    let accept = async {
        let attempt = b.accept().await.ok_or("closed")?;
        Ok::<_, Box<dyn Error + Send + Sync>>(attempt.finish().await?)
    };
    let (out, incoming) = tokio::join!(a.connect(b.id(), &address), accept);
    let (out, Inbound::Transfer(incoming)) = (out?, incoming?) else {
        return Err("expected a transfer".into());
    };
    let quiet = || -> OnProgress { Arc::new(|_| {}) };
    let files = [SourceFile::new(source)?];
    let yes = async |_: IncomingOffer| true;
    let begin = Instant::now();
    // Also ends once everything is in place, like a real transfer.
    let (sent, got) = tokio::join!(
        send(&out, &a, &files, |_| {}, quiet()),
        receive(&incoming, &b, folder, yes, quiet())
    );
    let took = begin.elapsed();
    sent?;
    describe(&out);
    for path in got? {
        fs::remove_file(path)?;
    }
    Ok(took)
}

/// Slow links whose radio pauses, as with a phone that saves power. They mostly
/// wait, so all of them run at the same time.
async fn pausing_links() -> Result<()> {
    println!("--- simulated Wi-Fi of 10 MB/s, 2 ms each way, room for 1 s");
    let mut runs = Vec::new();
    for (every_ms, pause_ms, loss) in [
        (0, 0, 0.0),
        (50, 10, 0.0),
        (100, 30, 0.0),
        (100, 95, 0.0),
        (300, 290, 0.0),
        (100, 30, 0.001),
        (100, 95, 0.001),
    ] {
        for ours in [false, true] {
            let link = Link {
                speed: 10e6,
                delay: Duration::from_millis(2),
                loss,
                queue: Duration::from_secs(1),
                pauses: (every_ms > 0).then(|| {
                    (
                        Duration::from_millis(every_ms),
                        Duration::from_millis(pause_ms),
                    )
                }),
            };
            let run = tokio::spawn(network(Some((link, unused())), ours, usize::MAX, SLOW_TIME));
            runs.push((every_ms, pause_ms, loss, ours, run));
        }
    }
    for (every_ms, pause_ms, loss, ours, run) in runs {
        let (bytes, time) = run.await??;
        let name = if ours { "ours" } else { "iroh's" };
        let speed = bytes as f64 / 1e6 / time.as_secs_f64();
        let loss = loss * 100.0;
        println!(
            "pauses {pause_ms:>3} of {every_ms:>3} ms, {loss:.1}% lost, {name:<6} {speed:>6.2} MB/s"
        );
    }
    Ok(())
}

#[tokio::main]
async fn main() -> Result<()> {
    let disk = PathBuf::from(std::env::args().nth(1).ok_or("give a folder")?);
    match std::env::args().nth(2).as_deref() {
        Some("pauses") => return pausing_links().await,
        Some("local") => {
            let (bytes, time) = network(None, true, 2 * SIZE, Duration::MAX).await?;
            row("network and encryption only, ours", bytes, time);
            return Ok(());
        }
        Some("files") => {
            let source = disk.join("source");
            if !source.exists() {
                fs::write(&source, vec![7; SIZE])?;
            }
            let time = whole_transfer(&source, &disk).await?;
            row("whole transfer, with files", SIZE, time);
            return Ok(());
        }
        _ => {}
    }
    println!("--- one processor, {} MiB on this disk", SIZE / MIB);
    local_stages(&disk)?;

    println!("--- two devices on this computer");
    for (ours, name) in [(false, "iroh's settings"), (true, "ours")] {
        let (bytes, time) = network(None, ours, 2 * SIZE, Duration::MAX).await?;
        let name = format!("network and encryption only, {name}");
        row(&name, bytes, time);
    }
    let source = disk.join("source");
    let time = whole_transfer(&source, &disk).await?;
    row("whole transfer, with files", SIZE, time);

    println!("--- simulated link of 60 MB/s, network and encryption only");
    let link = |delay_ms, loss, queue_ms| Link {
        speed: 60e6,
        delay: Duration::from_millis(delay_ms),
        loss,
        queue: Duration::from_millis(queue_ms),
        pauses: None,
    };
    for (delay_ms, loss, queue_ms) in [
        (1, 0.0, 30),
        (3, 0.0, 2),
        (3, 0.001, 30),
        (3, 0.005, 30),
        (10, 0.001, 30),
    ] {
        println!(
            "{delay_ms} ms each way, {:.1}% lost, room for {queue_ms} ms",
            loss * 100.0
        );
        let link = link(delay_ms, loss, queue_ms);
        for (ours, name) in [(false, "  iroh's settings"), (true, "  ours")] {
            let link = Some((link, unused()));
            let (bytes, time) = network(link, ours, usize::MAX, LINK_TIME).await?;
            row(name, bytes, time);
        }
    }

    println!("--- both at the same time on one such link, 3 ms each way, nothing lost");
    for queue_ms in [30, 2] {
        println!("room for {queue_ms} ms");
        let usage = unused();
        let run = |ours| {
            let link = Some((link(3, 0.0, queue_ms), usage.clone()));
            network(link, ours, usize::MAX, 2 * LINK_TIME)
        };
        let (theirs, ours) = tokio::join!(run(false), run(true));
        let (theirs, ours) = (theirs?, ours?);
        row("  iroh's settings", theirs.0, theirs.1);
        row("  ours", ours.0, ours.1);
    }
    Ok(())
}
