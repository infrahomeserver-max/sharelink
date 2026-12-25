//! Keeps one core for each data folder.
//!
//! Android can close the app's screen and open a new one in the same process.
//! The new screen starts a core of its own, but the old one would run on: it
//! would still be found by other devices, accept their connections, and ask
//! questions that no screen shows. Two of them would also write the same files.

use crate::api::engine::StartError;
use sharelink_core::{Engine, Event, KeyError, Store};
use std::collections::BTreeMap;
use std::path::PathBuf;
use tokio::sync::Mutex;
use tokio::sync::mpsc::UnboundedReceiver;

/// Locked during a whole start, so that starts run in the order they were made.
static RUNNING: Mutex<BTreeMap<PathBuf, Engine>> = Mutex::const_new(BTreeMap::new());

/// Starts the core, after stopping the one that uses the same folder.
/// Unfinished transfers of that one can be continued.
pub(crate) async fn start(
    store: Store,
    mdns: bool,
) -> Result<(Engine, UnboundedReceiver<Event>), StartError> {
    let folder = store.folder().canonicalize();
    let folder = folder.map_err(|e| StartError::from(e.to_string()))?;
    let mut running = RUNNING.lock().await;
    if let Some(old) = running.remove(&folder) {
        old.stop().await;
    }
    // On a thread of its own, since the app's sealer has to wait.
    let loading = tokio::task::spawn_blocking(move || (store.key(), store));
    let (key, store) = loading.await.map_err(|e| StartError::from(e.to_string()))?;
    let key = key.map_err(|e| StartError {
        key_unreadable: matches!(e, KeyError::Unreadable(_)),
        message: e.to_string(),
    })?;
    let (engine, events) = Engine::start(store, key, mdns).await?;
    running.insert(folder, engine.clone());
    Ok((engine, events))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    struct TempDir(PathBuf);

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[tokio::test]
    async fn a_new_start_stops_the_core_before_it() {
        let name = format!("sharelink-running-{}", std::process::id());
        let dir = TempDir(std::env::temp_dir().join(name));
        let begin = async |name: &str| {
            let store = Store::open(&dir.0.join(name)).unwrap();
            let started = start(store, false).await;
            started.map_err(|e| e.message).unwrap().0
        };
        let (old, other) = (begin("a").await, begin("b").await);
        assert!(!old.is_stopped());

        let new = begin("a").await;
        assert_eq!(new.id(), old.id());
        assert!(old.is_stopped(), "two cores use the same folder");
        assert!(!new.is_stopped());
        assert!(!other.is_stopped(), "it has a folder of its own");
    }
}
