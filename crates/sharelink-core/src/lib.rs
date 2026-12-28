//! Device identity, paired devices, and sending with automatic reconnection.
//! Shared by the command-line tool and the app.

mod engine;
mod history;
mod key;
mod lan;
mod scan;
mod show;
mod store;
mod unsent;
mod update;

pub use engine::{Engine, Event, OwnInvite};
pub use history::HistoryEntry;
pub use key::KeyError;
pub use lan::Lan;
pub use scan::{Scanned, read_code};
pub use sharelink_seal::Sealer;
pub use sharelink_transfer::cleanup::Removed;
pub use show::{SOURCE_URL, open_page, show_in_folder};
pub use store::{Appearance, DeviceInfo, Settings, Store, device_name};
pub use unsent::Unsent;
pub use update::{Updates, release_page};

use sharelink_net::{
    About, Connection, EndpointId, Error, Link, NetworkReport, Node, OnProgress, Result,
    SourceFile, send, watch_link,
};
use sharelink_transfer::cleanup::{KEEP, find_old};
use std::net::SocketAddr;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};
use tokio::sync::Notify;
use tokio::time::{sleep, timeout};

/// How long to keep trying without any progress.
const GIVE_UP_AFTER: Duration = Duration::from_secs(300);
const LONGEST_WAIT: Duration = Duration::from_secs(10);
/// For each of the two attempts to connect for pairing, and between them.
const PAIR_TIMEOUT: Duration = Duration::from_secs(20);
const PAIR_AGAIN_AFTER: Duration = Duration::from_secs(3);

/// Deletes what unfinished transfers left in the receive folder, once nothing
/// has arrived for them in 7 days. Reads the whole folder, so it can be slow.
pub fn remove_old_transfers(folder: &Path) -> Removed {
    find_old(folder, KEEP).remove()
}

/// Connects to a device to pair with it. Tries once more after a few seconds if
/// that fails. Nobody has been asked anything by then, so no question can appear
/// twice. Pairing itself is never repeated.
pub async fn connect_to_pair(
    node: &Node,
    id: EndpointId,
    addrs: &[SocketAddr],
) -> std::result::Result<Connection, String> {
    let attempt = async || match timeout(PAIR_TIMEOUT, node.connect_to_pair(id, addrs)).await {
        Ok(result) => result.map_err(|e| e.to_string()),
        Err(_) => Err("the other device did not answer".into()),
    };
    if let Ok(conn) = attempt().await {
        return Ok(conn);
    }
    sleep(PAIR_AGAIN_AFTER).await;
    attempt().await
}

/// What happens to the connection while files are sent.
pub enum ConnectionNews<'a> {
    /// It was lost, or could not be made. It is tried again.
    Lost(&'a Error),
    /// How it runs, about once a second.
    Runs(Link),
    /// What the other device says about itself.
    Met(About),
}

/// Sends files, and reconnects and resumes if the connection is lost. A notice
/// on `pause` stops with `Error::Paused`, and tells the other device. `addrs` is
/// asked for addresses before each attempt.
pub async fn send_until_done<Addrs: Future<Output = Vec<SocketAddr>>>(
    node: &Node,
    to: EndpointId,
    addrs: impl Fn() -> Addrs,
    files: &[SourceFile],
    on_progress: OnProgress,
    on_news: impl Fn(ConnectionNews),
    pause: &Notify,
) -> Result<NetworkReport> {
    let mut deadline = Instant::now() + GIVE_UP_AFTER;
    let mut wait = Duration::from_millis(500);
    loop {
        // The first report can be about what the receiver had before.
        let reports = Arc::new(AtomicU64::new(0));
        let tracked: OnProgress = {
            let (reports, on_progress) = (reports.clone(), on_progress.clone());
            Arc::new(move |p| {
                reports.fetch_add(1, Ordering::Relaxed);
                on_progress(p);
            })
        };
        let connect = async { node.connect(to, &addrs().await).await };
        let conn = tokio::select! {
            conn = connect => conn,
            () = pause.notified() => return Err(Error::Paused),
        };
        let result = match conn {
            Ok(conn) => {
                let met = |about| on_news(ConnectionNews::Met(about));
                let sending = send(&conn, node, files, met, tracked);
                tokio::pin!(sending);
                tokio::select! {
                    result = &mut sending => result,
                    never = watch_link(&conn, |link| on_news(ConnectionNews::Runs(link))) => {
                        match never {}
                    }
                    () = pause.notified() => {
                        // Before `sending` is dropped, which would cancel.
                        sharelink_net::pause(&conn);
                        return Err(Error::Paused);
                    }
                }
            }
            Err(e) => Err(e),
        };
        // Only a lost connection is worth another try.
        let Err(e @ Error::Connection(_)) = result else {
            return result;
        };
        if reports.load(Ordering::Relaxed) > 1 {
            deadline = Instant::now() + GIVE_UP_AFTER;
            wait = Duration::from_millis(500);
        }
        if node.is_closed() || Instant::now() >= deadline {
            return Err(e);
        }
        on_news(ConnectionNews::Lost(&e));
        tokio::select! {
            () = tokio::time::sleep(wait) => {}
            // No need to wait longer once it is back.
            () = node.wait_for(to) => {}
            () = pause.notified() => return Err(Error::Paused),
        }
        wait = (wait * 2).min(LONGEST_WAIT);
    }
}
