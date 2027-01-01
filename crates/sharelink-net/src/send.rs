//! The sending side of a transfer.

use crate::about::Features;
use crate::control::{Control, read, write};
use crate::limit::{Meter, Metered, Wait};
use crate::{
    About, CLOSE_CANCELLED, CLOSE_FAILED, CLOSE_NOT_PAIRED, CLOSE_PAUSED, CLOSE_REPLACED,
    Connection, EndpointId, Error, IN_FLIGHT, Node, OnProgress, Progress, Result,
};
use iroh::endpoint::{ConnectionError, RecvStream, SendStream};
use sharelink_proto::{
    Body, ChunkHeader, ChunkRange, FileEnd, FileEntry, Kept, ManifestPart, Offer, decode_kept,
};
use sharelink_transfer::{Hash, Layout};
use std::fmt::Display;
use std::fs::{File, Metadata};
use std::io::{ErrorKind, Read, Seek, SeekFrom};
use std::ops::Range;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, UNIX_EPOCH};
use tokio::sync::{Notify, mpsc, watch};
use tokio::task::{JoinSet, spawn_blocking};

/// How long a pause may take until the other device has confirmed it.
pub(crate) const PAUSE_LIMIT: Duration = Duration::from_secs(2);
/// Keeps each manifest message well under the size limit.
const ENTRIES_PER_PART: usize = 200;

/// A local file to send, as it was when the transfer was prepared.
#[derive(Debug, Clone)]
pub struct SourceFile {
    path: PathBuf,
    name: String,
    size: u64,
    modified_ms: i64,
}

impl SourceFile {
    pub fn new(path: &Path) -> Result<Self> {
        let meta = std::fs::metadata(path)?;
        if !meta.is_file() {
            let e = std::io::Error::new(ErrorKind::InvalidInput, "only plain files can be sent");
            return Err(e.into());
        }
        Ok(Self::with_name(path, file_name(path), &meta))
    }

    fn with_name(path: &Path, name: String, meta: &Metadata) -> Self {
        Self {
            path: path.into(),
            name,
            size: meta.len(),
            modified_ms: modified_ms(meta),
        }
    }

    pub fn name(&self) -> &str {
        &self.name
    }

    pub fn size(&self) -> u64 {
        self.size
    }

    /// Lists a file, or everything in a folder. Links and special files are
    /// skipped, and returned separately. Empty folders are not sent.
    pub fn collect(path: &Path) -> Result<(Vec<Self>, Vec<PathBuf>)> {
        if !path.is_dir() {
            return Ok((vec![Self::new(path)?], Vec::new()));
        }
        // Resolved first, so that "." has a name too.
        let root = path.canonicalize()?;
        let (mut files, mut skipped) = (Vec::new(), Vec::new());
        let mut folders = vec![(root.clone(), file_name(&root))];
        while let Some((folder, prefix)) = folders.pop() {
            for entry in std::fs::read_dir(folder)? {
                let path = entry?.path();
                let name = format!("{prefix}/{}", file_name(&path));
                let meta = std::fs::symlink_metadata(&path)?;
                if meta.is_dir() {
                    folders.push((path, name));
                } else if meta.is_file() {
                    files.push(Self::with_name(&path, name, &meta));
                } else {
                    skipped.push(path);
                }
            }
        }
        // A fixed order gives the same transfer ID next time.
        files.sort_by(|a, b| a.name.cmp(&b.name));
        Ok((files, skipped))
    }

    fn check_unchanged(&self, file: &File) -> Result<()> {
        let meta = file.metadata()?;
        if meta.len() != self.size || modified_ms(&meta) != self.modified_ms {
            return Err(Error::SourceChanged(self.name.clone()));
        }
        Ok(())
    }
}

fn file_name(path: &Path) -> String {
    let name = path.file_name().unwrap_or_default();
    name.to_string_lossy().into_owned()
}

fn modified_ms(meta: &Metadata) -> i64 {
    meta.modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_millis() as i64)
}

/// The same files between the same devices give the same ID, so sending them
/// again resumes an unfinished transfer.
pub fn transfer_id(from: EndpointId, to: EndpointId, files: &[SourceFile]) -> [u8; 16] {
    let mut hasher = blake3::Hasher::new_derive_key("sharelink 2026-12-20 transfer id v1");
    hasher.update(from.as_bytes());
    hasher.update(to.as_bytes());
    for f in files {
        hasher.update(&(f.name.len() as u64).to_le_bytes());
        hasher.update(f.name.as_bytes());
        hasher.update(&f.size.to_le_bytes());
        hasher.update(&f.modified_ms.to_le_bytes());
    }
    let mut id = [0; 16];
    hasher.finalize_xof().fill(&mut id);
    id
}

/// How the network did during a transfer. Shows why one was slow.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct NetworkReport {
    pub round_trip: Duration,
    pub packets: u64,
    pub lost: u64,
}

impl NetworkReport {
    pub(crate) fn new(conn: &Connection) -> Self {
        let stats = conn.stats();
        let round_trip = conn.paths().iter().map(|path| path.rtt()).min();
        Self {
            round_trip: round_trip.unwrap_or_default(),
            packets: stats.sent_packets,
            lost: stats.lost_packets,
        }
    }

    pub fn lost_percent(&self) -> f64 {
        self.lost as f64 * 100.0 / self.packets.max(1) as f64
    }
}

impl Display for NetworkReport {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "round trip {:.1} ms, {:.2}% of packets lost",
            self.round_trip.as_secs_f64() * 1e3,
            self.lost_percent()
        )
    }
}

/// Sends files over a connection, and returns once the receiver has them all.
/// `on_about` gets what the receiver says about itself. Progress is what the
/// receiver has stored, or for versions up to 0.1.5, what was handed over to
/// the network, which can be 100 MB more.
pub async fn send(
    conn: &Connection,
    me: &Node,
    files: &[SourceFile],
    on_about: impl FnOnce(About),
    on_progress: OnProgress,
) -> Result<NetworkReport> {
    let never = Notify::new();
    send_or_pause(conn, me, files, on_about, on_progress, &never).await
}

/// Like `send`. A notice on `pause` ends it with `Error::Paused`. The receiver
/// first gets up to 2 seconds to confirm what is on the way, so that both sides
/// show the same number.
pub async fn send_or_pause(
    conn: &Connection,
    me: &Node,
    files: &[SourceFile],
    on_about: impl FnOnce(About),
    on_progress: OnProgress,
    pause: &Notify,
) -> Result<NetworkReport> {
    // Dropping this future before it ends means that the user cancelled.
    let _guard = CancelOnDrop(conn);
    let mut result = send_inner(conn, me, files, on_about, &on_progress, pause).await;
    // If the receiver ended the transfer on purpose, trying again is no use.
    if let (Err(Error::Connection(_)), Some(ConnectionError::ApplicationClosed(close))) =
        (&result, conn.close_reason())
    {
        match u64::from(close.error_code) {
            CLOSE_FAILED => {
                let why = String::from_utf8_lossy(&close.reason).into_owned();
                result = Err(Error::Peer(why));
            }
            CLOSE_NOT_PAIRED => result = Err(Error::Removed),
            CLOSE_CANCELLED => result = Err(Error::Cancelled),
            CLOSE_PAUSED => {
                if let Some(kept) = decode_kept(&close.reason) {
                    // A number for a file that does not exist changes nothing.
                    let _ = report_kept(&on_progress, files, &kept);
                }
                result = Err(Error::Paused);
            }
            CLOSE_REPLACED => {
                result = Err(Error::Rejected("a newer attempt took over".into()));
            }
            _ => {}
        }
    }
    // Closing forgets the paths.
    let report = NetworkReport::new(conn);
    match &result {
        Ok(()) => conn.close(0u32.into(), b"done"),
        Err(Error::Paused) => crate::pause(conn),
        Err(_) => conn.close((CLOSE_FAILED as u32).into(), b"failed"),
    }
    result.map(|()| report)
}

/// Has no effect on a connection that is already closed.
struct CancelOnDrop<'a>(&'a Connection);

impl Drop for CancelOnDrop<'_> {
    fn drop(&mut self) {
        crate::cancel(self.0);
    }
}

async fn send_inner(
    conn: &Connection,
    me: &Node,
    files: &[SourceFile],
    on_about: impl FnOnce(About),
    on_progress: &OnProgress,
    pause: &Notify,
) -> Result<()> {
    let id = transfer_id(me.id(), conn.remote_id(), files);
    let (control, features) = tokio::select! {
        accepted = offer(conn, me, files, id, on_about) => accepted?,
        () = pause.notified() => return Err(Error::Paused),
    };
    let metered = Metered::new(conn);
    let (answers, rx) = mpsc::channel(4);
    let (stop, stopping) = watch::channel(false);
    let (tell_stored, stored) = watch::channel((0, 0));
    let mut receiver = Receiver {
        tx: control.tx,
        rx,
        tells: features.kept,
        stopping,
        stored,
    };
    let sending = async {
        for (i, file) in files.iter().enumerate() {
            let meter = &metered.1;
            send_file(conn, &mut receiver, id, i as u32, file, on_progress, meter).await?;
        }
        Ok(())
    };
    let too_long = async {
        pause.notified().await;
        stop.send_replace(true);
        tokio::time::sleep(PAUSE_LIMIT).await;
        // Before `sending` is dropped, since the receiver could take chunks
        // that end halfway for a lost connection.
        crate::pause(conn);
    };
    // In the same task, so that nothing is reported once this has ended.
    tokio::select! {
        result = sending => result,
        () = read_answers(conn, control.rx, files, on_progress, answers, tell_stored) => {
            Err(Error::Paused)
        }
        () = too_long => Err(Error::Paused),
    }
}

/// Offers the files, and waits until the receiver accepts.
async fn offer(
    conn: &Connection,
    me: &Node,
    files: &[SourceFile],
    id: [u8; 16],
    on_about: impl FnOnce(About),
) -> Result<(Control, Features)> {
    let (tx, rx) = conn.open_bi().await.map_err(Error::connection)?;
    let mut control = Control { tx, rx };

    control.send_hello(me).await?;
    control
        .send(Body::Offer(Offer {
            transfer_id: id.to_vec(),
            total_size: files.iter().map(|f| f.size).sum(),
            file_count: files.len() as u32,
        }))
        .await?;
    let entries: Vec<FileEntry> = files
        .iter()
        .enumerate()
        .map(|(i, f)| FileEntry {
            index: i as u32,
            path: f.name.clone(),
            size: f.size,
            modified_ms: f.modified_ms,
            executable: false,
            chunk_size: Layout::for_size(f.size).chunk_size(),
        })
        .collect();
    for part in entries.chunks(ENTRIES_PER_PART) {
        let files = part.to_vec();
        control
            .send(Body::ManifestPart(ManifestPart { files }))
            .await?;
    }

    let (about, features) = control.expect_hello().await?;
    on_about(about);
    match control.next().await? {
        Body::Accept(_) => Ok((control, features)),
        Body::Reject(reason) => Err(Error::Rejected(reason.text)),
        _ => Err(Error::Protocol("expected an answer to the offer")),
    }
}

/// The control stream once the receiver has accepted.
struct Receiver {
    tx: SendStream,
    rx: mpsc::Receiver<Result<Body>>,
    /// Whether it says how much it has stored.
    tells: bool,
    /// Set once the user here pauses.
    stopping: watch::Receiver<bool>,
    /// The latest file and how much of it is stored.
    stored: watch::Receiver<(u32, u64)>,
}

impl Receiver {
    async fn next(&mut self) -> Result<Body> {
        let ended = || Err(Error::Connection("no more answers".into()));
        self.rx.recv().await.unwrap_or_else(ended)
    }
}

/// Reads what the receiver says, also while chunks are sent. Reports how much
/// it has stored, and passes everything else on. Ends only if the receiver has
/// paused, and has confirmed that by then.
async fn read_answers(
    conn: &Connection,
    mut rx: RecvStream,
    files: &[SourceFile],
    on_progress: &OnProgress,
    answers: mpsc::Sender<Result<Body>>,
    stored: watch::Sender<(u32, u64)>,
) {
    loop {
        let answer = match read(&mut rx).await {
            Ok(Body::Kept(kept)) => match report_kept(on_progress, files, &kept) {
                Ok(()) => {
                    stored.send_replace((kept.file_index, kept.bytes));
                    continue;
                }
                Err(e) => Err(e),
            },
            Ok(Body::Paused(kept)) => {
                // A number for a file that does not exist changes nothing.
                let _ = report_kept(on_progress, files, &kept);
                // Here, since chunks that are dropped first would look like a
                // lost connection.
                return crate::pause(conn);
            }
            answer => answer,
        };
        let failed = answer.is_err();
        if answers.send(answer).await.is_err() || failed {
            break;
        }
    }
    // Whoever reads the answers decides what an error means.
    std::future::pending::<()>().await;
}

fn report_kept(on_progress: &OnProgress, files: &[SourceFile], kept: &Kept) -> Result<()> {
    let file = files.get(kept.file_index as usize);
    let file = file.ok_or(Error::Protocol("stored part of an unknown file"))?;
    report(on_progress, kept.file_index, kept.bytes, file.size);
    Ok(())
}

async fn send_file(
    conn: &Connection,
    receiver: &mut Receiver,
    transfer_id: [u8; 16],
    file_index: u32,
    source: &SourceFile,
    on_progress: &OnProgress,
    meter: &Arc<Meter>,
) -> Result<()> {
    let layout = Layout::for_size(source.size);
    let mut file = File::open(&source.path)?;
    source.check_unchanged(&file)?;
    let mut hashes = vec![None; layout.chunk_count() as usize];
    let mut stopping = receiver.stopping.clone();
    // Nothing is on the way before the first request.
    let mut first = tokio::select! {
        answer = receiver.next() => Some(answer?),
        _ = stopping.wait_for(|stop| *stop) => return Err(Error::Paused),
    };

    // The receiver asks again if a chunk arrived damaged.
    loop {
        let answer = match first.take() {
            Some(answer) => answer,
            None => receiver.next().await?,
        };
        let want = match answer {
            Body::Want(want) if want.file_index == file_index => want,
            Body::FileDone(done) if done.file_index == file_index => {
                if !done.error.is_empty() {
                    return Err(Error::Peer(done.error));
                }
                if receiver.tells {
                    report(on_progress, file_index, source.size, source.size);
                }
                return Ok(());
            }
            _ => return Err(Error::Protocol("unexpected message during a file")),
        };
        check_ranges(&want.ranges, layout.chunk_count())?;
        let mut done = kept(layout, want.ranges.iter().map(|r| r.start..r.end));
        let before = done;
        // Before anything new is sent, since that can take a while.
        if done > 0 {
            report(on_progress, file_index, done, source.size);
        }
        // Handing a chunk to the network says little about its arrival, so this
        // counts only for a receiver that says nothing itself.
        let handed_over = |done| {
            if !receiver.tells {
                report(on_progress, file_index, done, source.size);
            }
        };

        let (tx, mut rx) = mpsc::channel::<(u64, Hash, Vec<u8>)>(2);
        let reader = spawn_blocking(move || read_chunks(file, layout, &want.ranges, hashes, &tx));

        let mut streams = JoinSet::new();
        while let Some((chunk_index, hash, data)) = meter.time(Wait::Files, rx.recv()).await {
            if streams.len() >= IN_FLIGHT {
                done += joined(meter.time(Wait::Network, streams.join_next()).await)?;
                handed_over(done);
            }
            if *stopping.borrow() {
                break;
            }
            let (conn, meter) = (conn.clone(), meter.clone());
            let header = ChunkHeader {
                transfer_id,
                file_index,
                chunk_index,
                len: data.len() as u32,
                hash,
            };
            streams.spawn(async move {
                let len = data.len() as u64;
                // Waits only if the other device has not taken in earlier chunks.
                let opened = meter.time(Wait::Other, conn.open_uni()).await;
                let mut stream = opened.map_err(Error::connection)?;
                stream
                    .write_all(&header.encode())
                    .await
                    .map_err(Error::connection)?;
                stream
                    .write_chunk(data.into())
                    .await
                    .map_err(Error::connection)?;
                stream.finish().map_err(Error::connection)?;
                Ok::<u64, Error>(len)
            });
        }
        while !streams.is_empty() {
            done += joined(meter.time(Wait::Network, streams.join_next()).await)?;
            handed_over(done);
        }
        if *stopping.borrow() {
            if receiver.tells && done > before {
                let all = |stored: &(u32, u64)| stored.0 == file_index && stored.1 >= done;
                let _ = receiver.stored.wait_for(all).await;
            }
            return Err(Error::Paused);
        }

        (file, hashes) = reader.await.map_err(Error::connection)??;
        source.check_unchanged(&file)?;
        let all: Option<Vec<Hash>> = hashes.iter().copied().collect();
        let all = all.ok_or(Error::Protocol("internal: chunk hash missing"))?;
        let end = FileEnd {
            file_index,
            hash: layout.file_hash(&all)?.to_vec(),
        };
        write(&mut receiver.tx, Body::FileEnd(end)).await?;
    }
}

/// Bytes of a file that the receiver has already, if these chunks are missing.
/// The ranges must be inside the file, and must not overlap.
pub(crate) fn kept(layout: Layout, missing: impl IntoIterator<Item = Range<u64>>) -> u64 {
    // The last chunk can be shorter than the others.
    let at = |chunk| layout.offset(chunk).min(layout.size());
    let missing = missing.into_iter().map(|r| at(r.end) - at(r.start));
    layout.size() - missing.sum::<u64>()
}

fn joined(next: Option<std::result::Result<Result<u64>, tokio::task::JoinError>>) -> Result<u64> {
    next.map_or(Ok(0), |r| r.map_err(Error::connection)?)
}

fn report(on_progress: &OnProgress, file_index: u32, done: u64, size: u64) {
    on_progress(Progress {
        file_index,
        file_done: done.min(size),
        file_size: size,
    });
}

fn check_ranges(ranges: &[ChunkRange], count: u64) -> Result<()> {
    let mut at = 0;
    for r in ranges {
        if r.start < at || r.start >= r.end || r.end > count {
            return Err(Error::Protocol("invalid chunk range"));
        }
        at = r.end;
    }
    Ok(())
}

type ReadState = (File, Vec<Option<Hash>>);

/// Reads the wanted chunks in order, then hashes any others, which the file
/// hash also needs.
fn read_chunks(
    mut file: File,
    layout: Layout,
    ranges: &[ChunkRange],
    mut hashes: Vec<Option<Hash>>,
    tx: &mpsc::Sender<(u64, Hash, Vec<u8>)>,
) -> Result<ReadState> {
    for index in ranges.iter().flat_map(|r| r.start..r.end) {
        let data = read_chunk(&mut file, layout, index)?;
        let hash = layout.hash_chunk(index, &data);
        hashes[index as usize] = Some(hash);
        if tx.blocking_send((index, hash, data)).is_err() {
            return Err(Error::Connection("sending stopped".into()));
        }
    }
    for (i, slot) in hashes.iter_mut().enumerate() {
        if slot.is_none() {
            let data = read_chunk(&mut file, layout, i as u64)?;
            *slot = Some(layout.hash_chunk(i as u64, &data));
        }
    }
    Ok((file, hashes))
}

fn read_chunk(file: &mut File, layout: Layout, index: u64) -> Result<Vec<u8>> {
    let len = layout
        .chunk_len(index)
        .ok_or(Error::Protocol("invalid chunk range"))?;
    let mut data = vec![0; len as usize];
    file.seek(SeekFrom::Start(layout.offset(index)))?;
    file.read_exact(&mut data)?;
    Ok(data)
}
