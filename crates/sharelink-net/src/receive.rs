//! The receiving side of a transfer. Everything read here is untrusted.

use crate::control::Control;
use crate::{
    CLOSE_CANCELLED, CLOSE_FAILED, CLOSE_PAUSED, CLOSE_REPLACED, Connection, EndpointId, Error,
    IN_FLIGHT, OnProgress, Progress, Result, closed_with,
};
use iroh::endpoint::RecvStream;
use sharelink_proto::{Accept, Body, ChunkHeader, ChunkRange, FileDone, FileEntry, Reason, Want};
use sharelink_transfer::{FileMeta, Finished, Hash, Layout, PartialFile, check_space, name};
use std::collections::BTreeMap;
use std::future::Future;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};
use tokio::sync::mpsc;
use tokio::task::{JoinSet, spawn_blocking};

const MAX_FILES: u32 = 200_000;
/// All paths of one transfer together, in bytes.
const MAX_PATHS_LEN: usize = 64 << 20;
/// Keeps a request under the message size limit. The rest is asked for next.
const MAX_RANGES: usize = 40_000;
/// Rounds in a row without a single good chunk before giving up.
const MAX_FAILED_ROUNDS: u32 = 3;

/// How long to wait for a replaced transfer to save its state.
const REPLACE_TIMEOUT: Duration = Duration::from_secs(10);

type TransferKey = ([u8; 32], [u8; 16]);

/// The connection receiving each transfer, by sender and transfer ID.
static ACTIVE: Mutex<BTreeMap<TransferKey, Connection>> = Mutex::new(BTreeMap::new());

/// Registers a transfer while it runs. If the same device already has the same
/// transfer open, that connection is replaced: the sender has started again,
/// and the old connection may take long to be noticed as dead.
struct Active {
    key: TransferKey,
    conn: Connection,
}

impl Active {
    fn start(key: TransferKey, conn: &Connection) -> Self {
        let mut active = ACTIVE.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(old) = active.insert(key, conn.clone()) {
            old.close((CLOSE_REPLACED as u32).into(), b"replaced");
        }
        let conn = conn.clone();
        Self { key, conn }
    }
}

impl Drop for Active {
    fn drop(&mut self) {
        let mut active = ACTIVE.lock().unwrap_or_else(PoisonError::into_inner);
        let current = active.get(&self.key).map(Connection::stable_id);
        if current == Some(self.conn.stable_id()) {
            active.remove(&self.key);
        }
    }
}

/// What a device wants to send us.
#[derive(Debug, Clone)]
pub struct IncomingOffer {
    pub from: EndpointId,
    /// The same when an unfinished transfer is sent again.
    pub transfer_id: [u8; 16],
    /// Names as sent by the peer, in order. Escape them before display.
    pub files: Vec<(String, u64)>,
    pub total_size: u64,
}

/// Receives one transfer into a folder. `decide` is asked before anything is
/// written. If the connection is lost, received chunks are kept for resuming.
pub async fn receive<F, Fut>(
    conn: &Connection,
    root: &Path,
    decide: F,
    on_progress: OnProgress,
) -> Result<Vec<PathBuf>>
where
    F: FnOnce(IncomingOffer) -> Fut,
    Fut: Future<Output = bool>,
{
    let mut result = receive_inner(conn, root, decide, on_progress).await;
    if matches!(result, Err(Error::Connection(_))) {
        if closed_with(conn, CLOSE_CANCELLED) {
            result = Err(Error::Cancelled);
        } else if closed_with(conn, CLOSE_PAUSED) {
            result = Err(Error::Paused);
        }
    }
    match &result {
        // The sender closes once it has read our last message.
        Ok(_) | Err(Error::Rejected(_)) => {
            conn.closed().await;
        }
        Err(e) => conn.close((CLOSE_FAILED as u32).into(), reason(e).as_bytes()),
    }
    result
}

async fn receive_inner<F, Fut>(
    conn: &Connection,
    root: &Path,
    decide: F,
    on_progress: OnProgress,
) -> Result<Vec<PathBuf>>
where
    F: FnOnce(IncomingOffer) -> Fut,
    Fut: Future<Output = bool>,
{
    let (tx, rx) = conn.accept_bi().await.map_err(Error::connection)?;
    let mut control = Control { tx, rx };
    control.expect_hello().await?;
    let (transfer_id, total_size, entries) = read_manifest(&mut control).await?;
    control.send_hello().await?;

    let offer = IncomingOffer {
        from: conn.remote_id(),
        transfer_id,
        files: entries.iter().map(|e| (e.path.clone(), e.size)).collect(),
        total_size,
    };
    let peer = *conn.remote_id().as_bytes();
    let files: Vec<FileMeta> = entries
        .into_iter()
        .map(|entry| {
            Ok(FileMeta {
                peer,
                transfer_id,
                file_index: entry.index,
                layout: Layout::from_peer(entry.size, entry.chunk_size)?,
                path: entry.path,
                modified_ms: entry.modified_ms,
            })
        })
        .collect::<Result<_>>()?;
    // Checked first, since accepting would be of no use.
    let folder = root.to_path_buf();
    let (files, mut finished) = blocking(move || {
        let finished = Finished::load(&folder, &peer, &transfer_id)?;
        let files: Vec<_> = files.into_iter().map(|f| (finished.find(&f), f)).collect();
        let left = files.iter().filter(|(saved, _)| saved.is_none());
        let left: Vec<FileMeta> = left.map(|(_, meta)| meta.clone()).collect();
        check_space(&folder, &left)?;
        Ok((files, finished))
    })
    .await?;
    if !decide(offer).await {
        let text = String::from("not accepted");
        control
            .send(Body::Reject(Reason { text: text.clone() }))
            .await?;
        return Err(Error::Rejected(text));
    }
    control.send(Body::Accept(Accept {})).await?;
    let _active = Active::start((peer, transfer_id), conn);

    let mut paths = Vec::new();
    let count = files.len();
    for (saved, meta) in files {
        let file_index = meta.file_index;
        let received = match saved {
            // Saved by an earlier attempt, so nothing is asked for.
            Some(path) => Ok(path),
            None => {
                let received = receive_file(conn, &mut control, root, meta, &on_progress).await;
                if let (Ok(path), true) = (&received, count > 1) {
                    finished.add(file_index, path)?;
                }
                received
            }
        };
        let error = match &received {
            Ok(_) => String::new(),
            Err(Error::Connection(_)) => return received.map(|p| vec![p]),
            Err(e) => reason(e).into(),
        };
        control
            .send(Body::FileDone(FileDone { file_index, error }))
            .await?;
        paths.push(received?);
    }
    finished.clear()?;
    Ok(paths)
}

/// What the sender is told. Other details stay here, since they can contain
/// local paths.
fn reason(e: &Error) -> &'static str {
    let Error::Transfer(sharelink_transfer::Error::Io(e)) = e else {
        return "the file could not be received";
    };
    match e.kind() {
        ErrorKind::StorageFull | ErrorKind::QuotaExceeded => {
            "it has too little free space. Free some there, then send again to continue"
        }
        ErrorKind::FileTooLarge => "the file is too large for its disk",
        _ => "the file could not be saved",
    }
}

async fn read_manifest(control: &mut Control) -> Result<([u8; 16], u64, Vec<FileEntry>)> {
    let Body::Offer(offer) = control.next().await? else {
        return Err(Error::Protocol("expected an offer"));
    };
    let id = <[u8; 16]>::try_from(offer.transfer_id)
        .map_err(|_| Error::Protocol("transfer ID length"))?;
    if offer.file_count == 0 || offer.file_count > MAX_FILES {
        return Err(Error::Protocol("number of files"));
    }
    let mut entries: Vec<FileEntry> = Vec::new();
    let mut total = 0u64;
    let mut paths_len = 0;
    while entries.len() < offer.file_count as usize {
        let Body::ManifestPart(part) = control.next().await? else {
            return Err(Error::Protocol("expected the file list"));
        };
        if part.files.is_empty() {
            return Err(Error::Protocol("empty file list"));
        }
        for entry in part.files {
            if entry.index as usize != entries.len() || entry.index >= offer.file_count {
                return Err(Error::Protocol("file order"));
            }
            paths_len += entry.path.len();
            if paths_len > MAX_PATHS_LEN {
                return Err(Error::Protocol("length of the file list"));
            }
            // Checked before the user is asked.
            name::safe_components(&entry.path)?;
            Layout::from_peer(entry.size, entry.chunk_size)?;
            total = total
                .checked_add(entry.size)
                .ok_or(Error::Protocol("total size"))?;
            entries.push(entry);
        }
    }
    if total != offer.total_size {
        return Err(Error::Protocol("total size"));
    }
    Ok((id, total, entries))
}

async fn receive_file(
    conn: &Connection,
    control: &mut Control,
    root: &Path,
    meta: FileMeta,
    on_progress: &OnProgress,
) -> Result<PathBuf> {
    let root = root.to_path_buf();
    let opened = meta.clone();
    // Can take a while after a crash, when stored chunks are checked again.
    let mut part = blocking(move || {
        let start = Instant::now();
        loop {
            match PartialFile::open(&root, &opened) {
                // A replaced connection is still saving its state.
                Err(sharelink_transfer::Error::Busy) if start.elapsed() < REPLACE_TIMEOUT => {
                    std::thread::sleep(Duration::from_millis(20));
                }
                result => return Ok(result?),
            }
        }
    })
    .await?;
    let mut failed_rounds = 0;
    loop {
        let mut ranges = part.missing();
        ranges.truncate(MAX_RANGES);
        let ranges: Vec<ChunkRange> = ranges
            .into_iter()
            .map(|r| ChunkRange {
                start: r.start,
                end: r.end,
            })
            .collect();
        let wanted: u64 = ranges.iter().map(|r| r.end - r.start).sum();
        let request = Body::Want(Want {
            file_index: meta.file_index,
            ranges,
        });
        if let Err(e) = control.send(request).await {
            return Err(suspend(part, e).await);
        }

        let (stored, outcome) = receive_chunks(conn, part, &meta, wanted, on_progress).await?;
        part = stored;
        let good = match outcome {
            Ok(good) => good,
            Err(e) => return Err(suspend(part, e).await),
        };
        let hash = match control.next().await {
            Ok(Body::FileEnd(end)) if end.file_index == meta.file_index => end.hash,
            Ok(_) => {
                let e = Error::Protocol("expected the end of the file");
                return Err(suspend(part, e).await);
            }
            Err(e) => return Err(suspend(part, e).await),
        };
        if part.missing().is_empty() {
            let hash = Hash::try_from(hash).map_err(|_| Error::Protocol("hash length"))?;
            return blocking(move || Ok(part.finish(&hash)?)).await;
        }
        failed_rounds = if good == 0 { failed_rounds + 1 } else { 0 };
        if failed_rounds == MAX_FAILED_ROUNDS {
            let e = Error::Transfer(sharelink_transfer::Error::HashMismatch);
            return Err(suspend(part, e).await);
        }
    }
}

/// Receives the streams for one request. Always gives the file back, so that
/// its state can be saved. Returns how many chunks were good.
async fn receive_chunks(
    conn: &Connection,
    mut part: PartialFile,
    meta: &FileMeta,
    wanted: u64,
    on_progress: &OnProgress,
) -> Result<(PartialFile, Result<u64>)> {
    let layout = meta.layout;
    let file_index = meta.file_index;
    let mut done = layout
        .size()
        .saturating_sub(wanted * u64::from(layout.chunk_size()));
    let on_progress = on_progress.clone();

    let (tx, mut rx) = mpsc::channel::<(ChunkHeader, Vec<u8>)>(2);
    let writer = spawn_blocking(move || {
        let mut good = 0;
        while let Some((header, data)) = rx.blocking_recv() {
            match part.write_chunk(header.chunk_index, &header.hash, &data) {
                Ok(()) => good += 1,
                // Still missing, so it is asked for again.
                Err(sharelink_transfer::Error::HashMismatch) => continue,
                Err(e) => return (part, Err(Error::from(e))),
            }
            done = (done + data.len() as u64).min(layout.size());
            on_progress(Progress {
                file_index,
                file_done: done,
                file_size: layout.size(),
            });
        }
        (part, Ok(good))
    });

    let network = async {
        let mut streams = JoinSet::new();
        for _ in 0..wanted {
            if streams.len() >= IN_FLIGHT {
                joined(streams.join_next().await)?;
            }
            let stream = conn.accept_uni().await.map_err(Error::connection)?;
            streams.spawn(receive_chunk(stream, meta.clone(), tx.clone()));
        }
        while !streams.is_empty() {
            joined(streams.join_next().await)?;
        }
        Ok(())
    }
    .await;
    drop(tx);

    let (part, written) = writer.await.map_err(Error::connection)?;
    // A write error is the cause if both failed.
    let outcome = written.and_then(|good| network.map(|()| good));
    Ok((part, outcome))
}

fn joined(next: Option<std::result::Result<Result<()>, tokio::task::JoinError>>) -> Result<()> {
    next.map_or(Ok(()), |r| r.map_err(Error::connection)?)
}

async fn receive_chunk(
    mut stream: RecvStream,
    meta: FileMeta,
    tx: mpsc::Sender<(ChunkHeader, Vec<u8>)>,
) -> Result<()> {
    let mut header = [0; ChunkHeader::LEN];
    stream
        .read_exact(&mut header)
        .await
        .map_err(Error::connection)?;
    let header = ChunkHeader::decode(&header);
    if header.transfer_id != meta.transfer_id || header.file_index != meta.file_index {
        return Err(Error::Protocol("chunk for another file"));
    }
    // Checked before any memory is reserved.
    if meta.layout.chunk_len(header.chunk_index) != Some(header.len) {
        return Err(Error::Protocol("chunk length"));
    }
    let mut data = vec![0; header.len as usize];
    stream
        .read_exact(&mut data)
        .await
        .map_err(Error::connection)?;
    tx.send((header, data))
        .await
        .map_err(|_| Error::Connection("writing stopped".into()))
}

/// Saves the state for resuming, then passes on the original error.
async fn suspend(part: PartialFile, cause: Error) -> Error {
    match blocking(move || Ok(part.suspend()?)).await {
        Ok(()) => cause,
        // The next attempt checks the stored chunks instead.
        Err(_) => cause,
    }
}

async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T> + Send + 'static,
) -> Result<T> {
    spawn_blocking(work).await.map_err(Error::connection)?
}
