//! The receiving side of a transfer. Everything read here is untrusted.

use crate::control::{Control, write};
use crate::limit::{Meter, Metered, Wait};
use crate::send::{PAUSE_LIMIT, kept};
use crate::{
    About, CLOSE_CANCELLED, CLOSE_FAILED, CLOSE_PAUSED, CLOSE_REPLACED, Connection, EndpointId,
    Error, IN_FLIGHT, Node, OnProgress, Progress, Result, closed_with,
};
use iroh::endpoint::{RecvStream, SendStream};
use sharelink_proto::{
    Accept, Body, ChunkHeader, ChunkRange, FileDone, FileEntry, Kept, Reason, Want, encode_kept,
};
use sharelink_transfer::{
    CheckedFile, FileMeta, Finished, Hash, Layout, PartialFile, check_space, name,
};
use std::collections::BTreeMap;
use std::future::Future;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};
use tokio::sync::{Notify, mpsc, oneshot, watch};
use tokio::task::{JoinSet, spawn_blocking};
use tokio::time::timeout;

/// How often the sender is told how much is stored.
const TELL_EVERY: Duration = Duration::from_millis(250);

const MAX_FILES: u32 = 200_000;
/// All paths of one transfer together, in bytes.
const MAX_PATHS_LEN: usize = 64 << 20;
/// Keeps a request under the message size limit. The rest is asked for next.
const MAX_RANGES: usize = 40_000;
/// Rounds in a row without a single good chunk before giving up.
const MAX_FAILED_ROUNDS: u32 = 3;

/// How long to wait for a replaced transfer to save its state.
const REPLACE_TIMEOUT: Duration = Duration::from_secs(10);

/// Files saved at the same time. Flushing takes most of the time of a small
/// file, and disks flush many files together almost as fast as one. Each uses
/// two open files, and macOS allows a program only 256 by default.
const MAX_SAVING: usize = 32;
/// Larger files are saved before the next one starts, so that little is left
/// to flush when a connection ends.
const MAX_BACKGROUND_SIZE: u64 = 1 << 20;

type TransferKey = ([u8; 32], [u8; 16]);

/// The connection receiving each transfer, by sender and transfer ID. The
/// channel closes when that attempt no longer touches any files.
static ACTIVE: Mutex<BTreeMap<TransferKey, (Connection, watch::Receiver<()>)>> =
    Mutex::new(BTreeMap::new());

/// Registers a transfer while it runs, including files still being saved after
/// the connection ended. If the same device already has the same transfer open,
/// that connection is replaced: the sender has started again, and the old
/// connection may take long to be noticed as dead.
struct Active {
    key: TransferKey,
    conn: Connection,
    _running: watch::Sender<()>,
}

impl Active {
    /// Returns once an earlier attempt has saved its state. Otherwise a file it
    /// is still moving into place would be received a second time.
    async fn start(key: TransferKey, conn: &Connection) -> Result<Self> {
        let (this, old) = Self::register(key, conn);
        if let Some((old, mut running)) = old {
            old.close((CLOSE_REPLACED as u32).into(), b"replaced");
            // Nothing is ever sent, so this ends when the sender is dropped.
            let ended = tokio::time::timeout(REPLACE_TIMEOUT, running.changed()).await;
            if ended.is_err() {
                return Err(sharelink_transfer::Error::Busy.into());
            }
        }
        Ok(this)
    }

    fn register(
        key: TransferKey,
        conn: &Connection,
    ) -> (Self, Option<(Connection, watch::Receiver<()>)>) {
        let (_running, ended) = watch::channel(());
        let mut active = ACTIVE.lock().unwrap_or_else(PoisonError::into_inner);
        let old = active.insert(key, (conn.clone(), ended));
        let conn = conn.clone();
        let this = Self {
            key,
            conn,
            _running,
        };
        (this, old)
    }
}

impl Drop for Active {
    fn drop(&mut self) {
        let mut active = ACTIVE.lock().unwrap_or_else(PoisonError::into_inner);
        let current = active.get(&self.key).map(|(conn, _)| conn.stable_id());
        if current == Some(self.conn.stable_id()) {
            active.remove(&self.key);
        }
    }
}

/// Moves checked files into place, small ones in the background. They are
/// completed and recorded even if the transfer is dropped meanwhile.
struct Saver {
    tasks: JoinSet<Result<(u32, PathBuf)>>,
    /// Where each file of the transfer was saved.
    paths: Vec<Option<PathBuf>>,
    finished: Arc<Mutex<Finished>>,
    active: Arc<Active>,
}

impl Saver {
    /// Starts saving a file. An error can be from an earlier file.
    async fn add(&mut self, file_index: u32, file: CheckedFile) -> Result<()> {
        while let Some(saved) = self.tasks.try_join_next() {
            self.saved(saved)?;
        }
        if self.tasks.len() >= MAX_SAVING
            && let Some(saved) = self.tasks.join_next().await
        {
            self.saved(saved)?;
        }
        let small = file.size() <= MAX_BACKGROUND_SIZE;
        let (active, finished) = (self.active.clone(), self.finished.clone());
        self.tasks.spawn_blocking(move || {
            // Released last, once the file is recorded.
            let _active = active;
            let path = file.save()?;
            // A single file too: the connection can end before the sender hears
            // that it arrived, and it is then sent again.
            let mut finished = finished.lock().unwrap_or_else(PoisonError::into_inner);
            finished.add(file_index, &path)?;
            Ok((file_index, path))
        });
        if small { Ok(()) } else { self.wait().await }
    }

    /// Waits for all files, even if one fails. Returns the first error.
    async fn wait(&mut self) -> Result<()> {
        let mut result = Ok(());
        while let Some(saved) = self.tasks.join_next().await {
            result = result.and(self.saved(saved));
        }
        result
    }

    fn saved(
        &mut self,
        saved: std::result::Result<Result<(u32, PathBuf)>, tokio::task::JoinError>,
    ) -> Result<()> {
        let (file_index, path) = saved.map_err(Error::connection)??;
        if let Some(slot) = self.paths.get_mut(file_index as usize) {
            *slot = Some(path);
        }
        Ok(())
    }
}

/// What a device wants to send us.
#[derive(Debug, Clone)]
pub struct IncomingOffer {
    pub from: EndpointId,
    pub about: About,
    /// The same when an unfinished transfer is sent again.
    pub transfer_id: [u8; 16],
    /// Names as sent by the peer, in order. Escape them before display.
    pub files: Vec<(String, u64)>,
    pub total_size: u64,
    /// Whether the sender understands `ask_to_continue`.
    pub can_continue: bool,
}

/// Waits after `receive` until the sender has read that everything arrived, and
/// closes the connection. Needed only before the program ends. If the sender's
/// goodbye is lost, this takes until the connection times out, so tell the user
/// before.
pub async fn wait_for_sender(conn: &Connection) {
    conn.closed().await;
}

/// Receives one transfer into a folder. `decide` is asked before anything is
/// written. If the connection is lost, received chunks are kept for resuming.
///
/// Returns as soon as all files are in place. The connection stays open in the
/// background until the sender closes it.
pub async fn receive<F, Fut>(
    conn: &Connection,
    me: &Node,
    root: &Path,
    decide: F,
    on_progress: OnProgress,
) -> Result<Vec<PathBuf>>
where
    F: FnOnce(IncomingOffer) -> Fut,
    Fut: Future<Output = bool>,
{
    receive_or_pause(conn, me, root, decide, on_progress, &Notify::new()).await
}

/// The same, but a notice on `pause` stops with `Error::Paused`. What arrived is
/// stored first, and the sender is told how much that is.
pub async fn receive_or_pause<F, Fut>(
    conn: &Connection,
    me: &Node,
    root: &Path,
    decide: F,
    on_progress: OnProgress,
    pause: &Notify,
) -> Result<Vec<PathBuf>>
where
    F: FnOnce(IncomingOffer) -> Fut,
    Fut: Future<Output = bool>,
{
    let mut result = receive_inner(conn, me, root, decide, on_progress, pause).await;
    if matches!(result, Err(Error::Connection(_))) {
        if closed_with(conn, CLOSE_CANCELLED) {
            result = Err(Error::Cancelled);
        } else if closed_with(conn, CLOSE_PAUSED) {
            result = Err(Error::Paused);
        }
    }
    match &result {
        // Dropping the last handle closes the connection, which could take our
        // last message back. The sender would then start again.
        Ok(_) => {
            let conn = conn.clone();
            tokio::spawn(async move { wait_for_sender(&conn).await });
        }
        Err(Error::Rejected(_)) => wait_for_sender(conn).await,
        // The caller answers.
        Err(Error::Asked(_)) => {}
        Err(e) => conn.close((CLOSE_FAILED as u32).into(), reason(e).as_bytes()),
    }
    result
}

async fn receive_inner<F, Fut>(
    conn: &Connection,
    me: &Node,
    root: &Path,
    decide: F,
    on_progress: OnProgress,
    pause: &Notify,
) -> Result<Vec<PathBuf>>
where
    F: FnOnce(IncomingOffer) -> Fut,
    Fut: Future<Output = bool>,
{
    let (tx, rx) = conn.accept_bi().await.map_err(Error::connection)?;
    let mut control = Control { tx, rx };
    let (about, features) = control.expect_hello().await?;
    let (transfer_id, total_size, entries) = read_manifest(&mut control).await?;
    control.send_hello(me).await?;

    let offer = IncomingOffer {
        from: conn.remote_id(),
        about,
        transfer_id,
        files: entries.iter().map(|e| (e.path.clone(), e.size)).collect(),
        total_size,
        can_continue: features.can_continue,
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
    let files = blocking(move || {
        let finished = Finished::load(&folder, &peer, &transfer_id)?;
        let left = files.iter().filter(|f| finished.find(f).is_none());
        let left: Vec<FileMeta> = left.cloned().collect();
        check_space(&folder, &left)?;
        Ok(files)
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
    let active = Active::start((peer, transfer_id), conn).await?;

    // Looked up again, since an earlier attempt may have saved more files
    // before it ended.
    let folder = root.to_path_buf();
    let (files, paths, finished) = blocking(move || {
        let finished = Finished::load(&folder, &peer, &transfer_id)?;
        let paths = files.iter().map(|f| finished.find(f)).collect();
        Ok((files, paths, finished))
    })
    .await?;
    let mut saver = Saver {
        tasks: JoinSet::new(),
        paths,
        finished: Arc::new(Mutex::new(finished)),
        active: Arc::new(active),
    };
    let metered = Metered::new(conn);
    let run = Run {
        conn,
        meter: &metered.1,
        on_progress: &on_progress,
        pause,
        tell: features.kept,
        confirms: features.paused,
    };
    let received = receive_files(&run, &mut control, root, files, &mut saver).await;
    // After a lost connection too, so that these files are not sent again.
    let saved = saver.wait().await;
    received?;
    saved?;
    let mut finished = saver
        .finished
        .lock()
        .unwrap_or_else(PoisonError::into_inner);
    finished.clear()?;
    Ok(saver.paths.into_iter().flatten().collect())
}

/// What all files of a transfer have in common while they are received.
struct Run<'a> {
    conn: &'a Connection,
    meter: &'a Arc<Meter>,
    on_progress: &'a OnProgress,
    /// Notified when the user pauses.
    pause: &'a Notify,
    /// Whether the sender understands `Kept`. Versions up to 0.1.5 end the
    /// transfer when they get it.
    tell: bool,
    /// Whether the sender understands `Paused`. Versions up to 0.2.0 do not.
    confirms: bool,
}

impl Run<'_> {
    fn report(&self, meta: &FileMeta, done: u64) {
        (self.on_progress)(Progress {
            file_index: meta.file_index,
            file_done: done,
            file_size: meta.layout.size(),
        });
    }

    /// Saves the state, and tells the sender that this is a pause, with the
    /// number of bytes that are stored now.
    ///
    /// Closing sends a single packet. If that is lost, the sender takes the
    /// pause for a lost connection and starts again. So a message goes first,
    /// which is repeated until it arrives, and the sender closes.
    async fn stop(&self, control: &mut SendStream, part: PartialFile, meta: &FileMeta) -> Error {
        let stored = Kept {
            file_index: meta.file_index,
            bytes: kept(meta.layout, part.missing()),
        };
        self.report(meta, stored.bytes);
        let error = suspend(part, Error::Paused).await;
        if self.confirms {
            let confirmed = async {
                if write(control, Body::Paused(stored.clone())).await.is_ok() {
                    self.conn.closed().await;
                }
            };
            // Without an answer, closing is all that is left.
            let _ = timeout(PAUSE_LIMIT, confirmed).await;
        }
        // Has no effect if the sender has closed it.
        let code = CLOSE_PAUSED as u32;
        self.conn.close(code.into(), &encode_kept(&stored));
        error
    }
}

/// Receives each file in turn. The sender is told that a small file is done
/// once its hash is right, but the last file only once all are in place. A
/// sender that reports success is therefore never wrong.
async fn receive_files(
    run: &Run<'_>,
    control: &mut Control,
    root: &Path,
    files: Vec<FileMeta>,
    saver: &mut Saver,
) -> Result<()> {
    let last = files.last().map(|f| f.file_index);
    let meter = run.meter;
    for meta in files {
        let file_index = meta.file_index;
        // Files saved by an earlier attempt are not asked for.
        let known = matches!(saver.paths.get(file_index as usize), Some(Some(_)));
        let mut received = Ok(());
        if !known {
            received = match receive_file(run, control, root, meta).await {
                Ok(file) => meter.time(Wait::Files, saver.add(file_index, file)).await,
                Err(e) => Err(e),
            };
        }
        if received.is_ok() && last == Some(file_index) {
            received = saver.wait().await;
        }
        let error = match &received {
            Ok(()) => String::new(),
            Err(Error::Connection(_) | Error::Paused) => return received,
            Err(e) => reason(e).into(),
        };
        control
            .send(Body::FileDone(FileDone { file_index, error }))
            .await?;
        received?;
    }
    Ok(())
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
    run: &Run<'_>,
    control: &mut Control,
    root: &Path,
    meta: FileMeta,
) -> Result<CheckedFile> {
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
        let kept = kept(meta.layout, ranges.iter().map(|r| r.start..r.end));
        // Before anything new arrives, since that can take a while.
        if kept > 0 {
            run.report(&meta, kept);
        }
        let request = Body::Want(Want {
            file_index: meta.file_index,
            ranges,
        });
        if let Err(e) = control.send(request).await {
            return Err(suspend(part, e).await);
        }

        let (stored, outcome) =
            receive_chunks(run, &mut control.tx, part, &meta, (wanted, kept)).await?;
        part = stored;
        let good = match outcome {
            Ok(good) => good,
            Err(Error::Paused) => return Err(run.stop(&mut control.tx, part, &meta).await),
            Err(e) => return Err(suspend(part, e).await),
        };
        let end = tokio::select! {
            end = control.next() => end,
            () = run.pause.notified() => {
                return Err(run.stop(&mut control.tx, part, &meta).await);
            }
        };
        let hash = match end {
            Ok(Body::FileEnd(end)) if end.file_index == meta.file_index => end.hash,
            Ok(_) => {
                let e = Error::Protocol("expected the end of the file");
                return Err(suspend(part, e).await);
            }
            Err(e) => return Err(suspend(part, e).await),
        };
        if part.missing().is_empty() {
            let hash = Hash::try_from(hash).map_err(|_| Error::Protocol("hash length"))?;
            return blocking(move || Ok(part.check(&hash)?)).await;
        }
        failed_rounds = if good == 0 { failed_rounds + 1 } else { 0 };
        if failed_rounds == MAX_FAILED_ROUNDS {
            let e = Error::Transfer(sharelink_transfer::Error::HashMismatch);
            return Err(suspend(part, e).await);
        }
    }
}

/// Receives the streams for one request: the number of chunks, after so many
/// bytes that are here already. Always gives the file back, so that its state
/// can be saved. Returns how many chunks were good. Meanwhile, the sender is
/// told on `control` how much is stored.
async fn receive_chunks(
    run: &Run<'_>,
    control: &mut SendStream,
    mut part: PartialFile,
    meta: &FileMeta,
    (wanted, mut done): (u64, u64),
) -> Result<(PartialFile, Result<u64>)> {
    let layout = meta.layout;
    let file_index = meta.file_index;
    let on_progress = run.on_progress.clone();
    let stored_bytes = Arc::new(AtomicU64::new(done));
    let mut told = done;

    let (tx, mut rx) = mpsc::channel::<(ChunkHeader, Vec<u8>)>(2);
    let meter = run.meter.clone();
    let counter = stored_bytes.clone();
    let writer = spawn_blocking(move || {
        let mut good = 0;
        while let Some((header, data)) =
            meter.time_blocking(Wait::NetworkOrOther, || rx.blocking_recv())
        {
            let stored = meter.time_blocking(Wait::Files, || {
                part.write_chunk(header.chunk_index, &header.hash, &data)?;
                done = (done + data.len() as u64).min(layout.size());
                counter.store(done, Ordering::Relaxed);
                on_progress(Progress {
                    file_index,
                    file_done: done,
                    file_size: layout.size(),
                });
                Ok(())
            });
            match stored {
                Ok(()) => good += 1,
                // Still missing, so it is asked for again.
                Err(sharelink_transfer::Error::HashMismatch) => {}
                Err(e) => return (part, Err(Error::from(e))),
            }
        }
        (part, Ok(good))
    });

    let (stop, stopping) = watch::channel(false);
    let arriving = async |streams: &mut JoinSet<Result<()>>| {
        for _ in 0..wanted {
            if streams.len() >= IN_FLIGHT {
                joined(streams.join_next().await)?;
            }
            let mut stream = run.conn.accept_uni().await.map_err(Error::connection)?;
            let (conn, mut stopping) = (run.conn.clone(), stopping.clone());
            let (meta, tx) = (meta.clone(), tx.clone());
            streams.spawn(async move {
                tokio::select! {
                    result = receive_chunk(&mut stream, meta, tx) => return result,
                    _ = stopping.wait_for(|stop| *stop) => {}
                }
                // Dropping a stream tells the sender at once, which would look
                // like a lost connection if that came before the pause.
                conn.closed().await;
                drop(stream);
                Err(Error::Paused)
            });
        }
        while !streams.is_empty() {
            joined(streams.join_next().await)?;
        }
        Ok(())
    };
    let (ended, mut end) = oneshot::channel::<()>();
    let network = async {
        let mut streams = JoinSet::new();
        let result = tokio::select! {
            result = arriving(&mut streams) => result,
            () = run.pause.notified() => Err(Error::Paused),
        };
        if matches!(result, Err(Error::Paused)) {
            // `Run::stop` closes the connection, which ends them.
            stop.send_replace(true);
            streams.detach_all();
        }
        drop(ended);
        result
    };
    // Never dropped halfway, since that could cut a message in two.
    let telling = async {
        while run.tell && timeout(TELL_EVERY, &mut end).await.is_err() {
            let bytes = stored_bytes.load(Ordering::Relaxed);
            if bytes != told {
                told = bytes;
                let kept = Body::Kept(Kept { file_index, bytes });
                // A lost connection ends the rest too.
                if write(control, kept).await.is_err() {
                    break;
                }
            }
        }
    };
    let (network, ()) = tokio::join!(network, telling);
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
    stream: &mut RecvStream,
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
