//! Lets the core use the encryption that only the app can reach.
//!
//! Android can close the app's screen and open a new one in the same process
//! at any time, for example when the system's theme changes. The Dart code of
//! the old screen is then gone, and a question to it is never answered. The
//! core holds the lock on the key while it asks, so the start of the new
//! screen would wait forever. Therefore a new start ends the one before it.

use flutter_rust_bridge::DartFnFuture;
use sharelink_core::Sealer;
use std::fmt;
use std::io::{Error, Result};
use std::sync::{Mutex, PoisonError};
use tokio::runtime::Handle;
use tokio::sync::watch;

pub(crate) type AppFunction = Box<dyn Fn(Vec<u8>) -> DartFnFuture<Vec<u8>> + Send + Sync>;

/// Belongs to the newest sealer. Those before it notice that theirs is gone.
static NEWEST: Mutex<Option<watch::Sender<()>>> = Mutex::new(None);

/// Passes the key to the app and back. Must not be used on an async thread.
pub(crate) struct AppSealer {
    runtime: Handle,
    seal: AppFunction,
    open: AppFunction,
    /// Closed once there is a newer sealer.
    newest: watch::Receiver<()>,
}

impl AppSealer {
    /// Ends whatever an earlier sealer waits for. There must be only one start
    /// at a time, which the app ensures for each screen.
    pub(crate) fn new(runtime: Handle, seal: AppFunction, open: AppFunction) -> Self {
        let (sender, newest) = watch::channel(());
        *NEWEST.lock().unwrap_or_else(PoisonError::into_inner) = Some(sender);
        Self {
            runtime,
            seal,
            open,
            newest,
        }
    }

    fn call(&self, function: &AppFunction, data: &[u8]) -> Result<Vec<u8>> {
        let mut newest = self.newest.clone();
        let result = self.runtime.block_on(async {
            tokio::select! {
                // In this order, so that a sealer that was replaced does not
                // even ask: sealing again would replace the system's key.
                biased;
                _ = newest.changed() => Err(Error::other("the app has started again")),
                result = async { function(data.to_vec()).await } => Ok(result),
            }
        })?;
        if result.is_empty() {
            return Err(Error::other("Android's key store refused"));
        }
        Ok(result)
    }
}

impl Sealer for AppSealer {
    fn seal(&self, secret: &[u8]) -> Result<Vec<u8>> {
        self.call(&self.seal, secret)
    }

    fn open(&self, sealed: &[u8]) -> Result<Vec<u8>> {
        self.call(&self.open, sealed)
    }
}

impl fmt::Debug for AppSealer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("AppSealer")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use sharelink_core::Store;
    use std::future::{pending, ready};
    use std::path::{Path, PathBuf};
    use std::sync::mpsc::{Receiver, channel};
    use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
    use std::time::Duration;
    use std::{fs, thread};
    use tokio::runtime::Runtime;

    /// Far longer than any step here needs.
    const LONG: Duration = Duration::from_secs(10);

    /// A new start ends the one before it in the whole process, so these tests
    /// must not run at the same time.
    static ONE_AT_A_TIME: Mutex<()> = Mutex::new(());

    fn alone() -> MutexGuard<'static, ()> {
        ONE_AT_A_TIME.lock().unwrap_or_else(PoisonError::into_inner)
    }

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(name: &str) -> Self {
            let name = format!("sharelink-sealer-{name}-{}", std::process::id());
            Self(std::env::temp_dir().join(name))
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn flip(data: Vec<u8>) -> Vec<u8> {
        data.iter().map(|b| b ^ 0x5a).collect()
    }

    fn answers() -> AppFunction {
        Box::new(|data| Box::pin(ready(flip(data))))
    }

    /// Like a screen that Android closed: it gets the question, and its answer
    /// never comes. The receiver hears of each question.
    fn never_answers() -> (AppFunction, Receiver<()>) {
        let (asked, questions) = channel();
        let function: AppFunction = Box::new(move |_| {
            let _ = asked.send(());
            Box::pin(pending())
        });
        (function, questions)
    }

    /// Loads the key like the start of the app does. The receiver gets the
    /// device ID or the error.
    fn load(folder: &Path, sealer: AppSealer) -> Receiver<std::result::Result<String, String>> {
        let store = Store::open(folder).unwrap().with_sealer(Arc::new(sealer));
        let (done, result) = channel();
        // Not a thread of the runtime, which would wait for it if the test fails.
        thread::spawn(move || {
            let key = store.key().map(|key| key.public().to_string());
            let _ = done.send(key.map_err(|e| e.to_string()));
        });
        result
    }

    #[test]
    fn a_new_start_does_not_wait_for_a_screen_that_is_gone() {
        let _alone = alone();
        let runtime = Runtime::new().unwrap();
        let sealer = |seal, open| AppSealer::new(runtime.handle().clone(), seal, open);

        // Gone while encrypting the first key, or while checking the result.
        for encrypts in [false, true] {
            let dir = TempDir::new(if encrypts { "check" } else { "encrypt" });
            let (silent, questions) = never_answers();
            let first = if encrypts {
                sealer(answers(), silent)
            } else {
                sealer(silent, answers())
            };
            let first = load(&dir.0, first);
            questions.recv_timeout(LONG).expect("the first start asks");

            let second = load(&dir.0, sealer(answers(), answers()));
            let id = second.recv_timeout(LONG).expect("the second start hangs");
            let id = id.unwrap();
            assert!(first.recv_timeout(LONG).unwrap().is_err());

            // The first start has not replaced or removed the key.
            let third = load(&dir.0, sealer(answers(), answers()));
            assert_eq!(third.recv_timeout(LONG).unwrap(), Ok(id));
        }
    }

    #[test]
    fn a_start_that_was_replaced_asks_for_nothing_more() {
        let _alone = alone();
        let runtime = Runtime::new().unwrap();
        let (silent, questions) = never_answers();
        let old = AppSealer::new(runtime.handle().clone(), silent, answers());
        let new = AppSealer::new(runtime.handle().clone(), answers(), answers());

        // Encrypting again would replace the key that the new start uses.
        let (done, result) = channel();
        thread::spawn(move || done.send(old.seal(b"key").is_err()));
        assert_eq!(result.recv_timeout(LONG), Ok(true));
        assert!(questions.try_recv().is_err(), "the app was asked");
        assert_eq!(new.seal(b"key").unwrap(), flip(b"key".to_vec()));
    }
}
