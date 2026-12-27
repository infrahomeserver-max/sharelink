//! What holds a transfer up: a disk, the network or the other device.
//!
//! A transfer reports what it waits for, and `watch_link` reads it. Only for
//! the screen: nothing depends on it, and nothing of it is sent.

use iroh::endpoint::Connection;
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

/// What a transfer has waited for most, during about the last second.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Limit {
    /// This device reads, writes or checks files too slowly.
    ThisDevice,
    /// The other device does not take in more.
    OtherDevice,
    Network,
    /// A receiver cannot tell these two apart.
    NetworkOrOther,
    /// Nothing for most of the time, as with many small files.
    #[default]
    Unclear,
}

#[derive(Debug, Clone, Copy)]
pub(crate) enum Wait {
    Files,
    Other,
    Network,
    NetworkOrOther,
}

/// The time spent on each kind of wait so far, in nanoseconds.
#[derive(Debug, Default)]
pub(crate) struct Meter([AtomicU64; 4]);

impl Meter {
    pub(crate) fn add(&self, wait: Wait, time: Duration) {
        let time = u64::try_from(time.as_nanos()).unwrap_or(u64::MAX);
        self.0[wait as usize].fetch_add(time, Ordering::Relaxed);
    }

    pub(crate) async fn time<T>(&self, wait: Wait, work: impl Future<Output = T>) -> T {
        let begin = Instant::now();
        let result = work.await;
        self.add(wait, begin.elapsed());
        result
    }

    pub(crate) fn time_blocking<T>(&self, wait: Wait, work: impl FnOnce() -> T) -> T {
        let begin = Instant::now();
        let result = work();
        self.add(wait, begin.elapsed());
        result
    }

    fn read(&self) -> [u64; 4] {
        [0, 1, 2, 3].map(|i| self.0[i].load(Ordering::Relaxed))
    }
}

/// Meters of the running transfers, by connection.
static METERS: Mutex<BTreeMap<usize, Arc<Meter>>> = Mutex::new(BTreeMap::new());

/// Lets `watch_link` see a meter while the transfer runs.
pub(crate) struct Metered(usize, pub(crate) Arc<Meter>);

impl Metered {
    pub(crate) fn new(conn: &Connection) -> Self {
        let (id, meter) = (conn.stable_id(), Arc::<Meter>::default());
        let mut meters = METERS.lock().unwrap_or_else(PoisonError::into_inner);
        meters.insert(id, meter.clone());
        Self(id, meter)
    }
}

impl Drop for Metered {
    fn drop(&mut self) {
        let mut meters = METERS.lock().unwrap_or_else(PoisonError::into_inner);
        meters.remove(&self.0);
    }
}

/// Compares two looks at a connection's meter.
#[derive(Debug, Default)]
pub(crate) struct LimitWatch([u64; 4]);

impl LimitWatch {
    pub(crate) fn look(&mut self, conn: &Connection, passed: Duration) -> Limit {
        let meters = METERS.lock().unwrap_or_else(PoisonError::into_inner);
        let meter = meters.get(&conn.stable_id());
        meter.map_or(Limit::Unclear, |meter| self.compare(meter.read(), passed))
    }

    fn compare(&mut self, now: [u64; 4], passed: Duration) -> Limit {
        let before = std::mem::replace(&mut self.0, now);
        let kinds = [
            Limit::ThisDevice,
            Limit::OtherDevice,
            Limit::Network,
            Limit::NetworkOrOther,
        ];
        let spent = now.iter().zip(before).map(|(now, b)| now.saturating_sub(b));
        let most = kinds.into_iter().zip(spent).max_by_key(|(_, time)| *time);
        match most {
            Some((kind, time)) if u128::from(time) * 2 > passed.as_nanos() => kind,
            _ => Limit::Unclear,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SECOND: Duration = Duration::from_secs(1);

    fn waited(all: &[(Wait, u64)]) -> Limit {
        let meter = Meter::default();
        for (wait, ms) in all {
            meter.add(*wait, Duration::from_millis(*ms));
        }
        LimitWatch::default().compare(meter.read(), SECOND)
    }

    #[test]
    fn names_what_took_most_of_the_time() {
        assert_eq!(
            waited(&[(Wait::Network, 900), (Wait::Files, 50)]),
            Limit::Network
        );
        assert_eq!(
            waited(&[(Wait::Files, 700), (Wait::Network, 200)]),
            Limit::ThisDevice
        );
        assert_eq!(
            waited(&[(Wait::NetworkOrOther, 990)]),
            Limit::NetworkOrOther
        );
        // Several streams wait for the other device at the same time.
        assert_eq!(
            waited(&[(Wait::Other, 5000), (Wait::Network, 950)]),
            Limit::OtherDevice
        );
    }

    #[test]
    fn does_not_guess() {
        assert_eq!(waited(&[]), Limit::Unclear);
        assert_eq!(
            waited(&[(Wait::Network, 300), (Wait::Files, 300)]),
            Limit::Unclear
        );
    }

    #[test]
    fn only_the_time_since_the_last_look_counts() {
        let (meter, mut watch) = (Meter::default(), LimitWatch::default());
        meter.add(Wait::Files, 10 * SECOND);
        assert_eq!(watch.compare(meter.read(), 10 * SECOND), Limit::ThisDevice);
        meter.add(Wait::Network, SECOND);
        assert_eq!(watch.compare(meter.read(), SECOND), Limit::Network);
        assert_eq!(watch.compare(meter.read(), SECOND), Limit::Unclear);
    }
}
