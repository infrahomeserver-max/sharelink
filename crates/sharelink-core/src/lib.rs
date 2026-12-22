//! Device identity, paired devices, and sending with automatic reconnection.
//! Shared by the command-line tool and the app.

mod engine;
mod store;

pub use engine::{Engine, Event, OwnInvite};
pub use sharelink_transfer::cleanup::Removed;
pub use store::{Settings, Store, device_name};

use sharelink_net::{EndpointId, Error, Node, OnProgress, Result, SourceFile, send};
use sharelink_transfer::cleanup::{KEEP, find_old};
use std::net::SocketAddr;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

/// How long to keep trying without any progress.
const GIVE_UP_AFTER: Duration = Duration::from_secs(300);
const LONGEST_PAUSE: Duration = Duration::from_secs(10);

/// Deletes what unfinished transfers left in the receive folder, once nothing
/// has arrived for them in 7 days. Reads the whole folder, so it can be slow.
pub fn remove_old_transfers(folder: &Path) -> Removed {
    find_old(folder, KEEP).remove()
}

/// Sends files, and reconnects and resumes if the connection is lost.
/// `on_retry` is told why each time.
pub async fn send_until_done(
    node: &Node,
    to: EndpointId,
    addrs: &[SocketAddr],
    files: &[SourceFile],
    on_progress: OnProgress,
    on_retry: impl Fn(&Error),
) -> Result<()> {
    let mut deadline = Instant::now() + GIVE_UP_AFTER;
    let mut pause = Duration::from_millis(500);
    loop {
        let progressed = Arc::new(AtomicBool::new(false));
        let tracked: OnProgress = {
            let (progressed, on_progress) = (progressed.clone(), on_progress.clone());
            Arc::new(move |p| {
                progressed.store(true, Ordering::Relaxed);
                on_progress(p);
            })
        };
        let result = match node.connect(to, addrs).await {
            Ok(conn) => send(&conn, node.id(), files, tracked).await,
            Err(e) => Err(e),
        };
        // Only a lost connection is worth another try.
        let Err(e @ Error::Connection(_)) = result else {
            return result;
        };
        if progressed.load(Ordering::Relaxed) {
            deadline = Instant::now() + GIVE_UP_AFTER;
            pause = Duration::from_millis(500);
        }
        if node.is_closed() || Instant::now() >= deadline {
            return Err(e);
        }
        on_retry(&e);
        tokio::time::sleep(pause).await;
        pause = (pause * 2).min(LONGEST_PAUSE);
    }
}
