//! How much data may be on its way at once (congestion control).
//!
//! The usual controllers take every lost packet as a sign that the network is
//! overloaded, and slow down by about a third. Wi-Fi also loses single packets
//! when it is not. At 60 MB/s and a 6 ms round trip, losing one packet in 1000
//! left only 9 MB/s (`scripts/stages.sh`).
//!
//! An overloaded network first fills a queue, which makes the round trip
//! longer. So a loss counts only if the round trip is longer than it could be,
//! or if more than 2% is lost. When it counts, the reaction is the usual one,
//! so that other traffic on the network gets its share.

use iroh::endpoint::{Controller, ControllerFactory, ControllerMetrics, RttEstimator};
use std::any::Any;
use std::sync::Arc;
use std::time::{Duration, Instant};

/// The same start as in RFC 9002, with 1200 byte packets.
const INITIAL_WINDOW: u64 = 12_000;
/// A longer round trip than the shortest one plus this means a queue.
const QUEUE_DELAY: Duration = Duration::from_millis(5);
/// More loss than one in this many bytes always counts.
const HEAVY_LOSS: u64 = 50;
/// The share of loss is taken over about this many bytes, so that single
/// packets do not look like heavy loss.
const LOSS_SAMPLE: u64 = 1 << 20;
/// Without a queue, the window grows by one part in this many per round trip.
const GROWTH: u64 = 16;

#[derive(Debug, Clone, Default)]
pub struct LocalNetwork;

impl ControllerFactory for LocalNetwork {
    fn build(self: Arc<Self>, _now: Instant, current_mtu: u16) -> Box<dyn Controller> {
        Box::new(Window::new(current_mtu))
    }
}

#[derive(Debug, Clone)]
struct Window {
    mtu: u64,
    /// Bytes that may be on their way.
    size: u64,
    /// Below this, the window doubles every round trip.
    fast_until: u64,
    /// Bytes acknowledged since the window last grew by one packet.
    credit: u64,
    /// When the window last shrank. Losses of packets sent before are old news.
    shrank: Option<Instant>,
    /// What to go back to if a loss turns out to be none.
    before: Option<(u64, u64)>,
    queue: bool,
    /// Of about the last `LOSS_SAMPLE` bytes.
    acked: u64,
    lost: u64,
}

impl Window {
    fn new(mtu: u16) -> Self {
        Self {
            mtu: mtu.into(),
            size: INITIAL_WINDOW,
            fast_until: u64::MAX,
            credit: 0,
            shrank: None,
            before: None,
            queue: false,
            acked: 0,
            lost: 0,
        }
    }

    fn smallest(&self) -> u64 {
        2 * self.mtu
    }

    fn is_old(&self, sent: Instant) -> bool {
        self.shrank.is_some_and(|shrank| sent <= shrank)
    }

    fn sample(&mut self, acked: u64, lost: u64) {
        self.acked += acked;
        self.lost += lost;
        if self.acked + self.lost > LOSS_SAMPLE {
            self.acked /= 2;
            self.lost /= 2;
        }
    }

    fn acknowledged(&mut self, bytes: u64, round_trip: Duration, shortest: Duration) {
        self.queue = round_trip > shortest + QUEUE_DELAY.max(shortest / 2);
        if self.size < self.fast_until {
            if !self.queue {
                self.size = self.size.saturating_add(bytes);
                return;
            }
            // Fast enough. Losses would follow soon.
            self.fast_until = self.size;
        }
        self.credit += bytes;
        // One packet per round trip is what others do too.
        let step = if self.queue {
            self.size
        } else {
            (self.mtu * GROWTH).min(self.size)
        };
        while self.credit >= step {
            self.credit -= step;
            self.size = self.size.saturating_add(self.mtu);
        }
    }

    /// Whether packets lost now are a sign of an overloaded network.
    fn overloaded(&self) -> bool {
        // A few packets say nothing about the share.
        let enough = self.lost >= 4 * self.mtu;
        self.queue || (enough && self.lost * HEAVY_LOSS > self.acked + self.lost)
    }

    fn shrink(&mut self, now: Instant) {
        self.before = Some((self.size, self.fast_until));
        self.size = (self.size / 10 * 7).max(self.smallest());
        self.fast_until = self.size;
        self.credit = 0;
        self.shrank = Some(now);
        // A new share, so that the same losses do not count twice.
        (self.acked, self.lost) = (0, 0);
    }
}

impl Controller for Window {
    fn on_ack(
        &mut self,
        _now: Instant,
        sent: Instant,
        bytes: u64,
        _pn: u64,
        app_limited: bool,
        rtt: &RttEstimator,
    ) {
        self.sample(bytes, 0);
        // Without enough to send, nothing is learned about a larger window.
        if !app_limited && !self.is_old(sent) {
            self.acknowledged(bytes, rtt.get(), rtt.min());
        }
    }

    fn on_congestion_event(
        &mut self,
        now: Instant,
        sent: Instant,
        is_persistent_congestion: bool,
        is_ecn: bool,
        lost_bytes: u64,
        _largest_lost_pn: u64,
    ) {
        self.sample(0, lost_bytes);
        if is_persistent_congestion {
            // Nothing arrives any more. Start again carefully.
            self.shrink(now);
            self.size = self.smallest();
            self.before = None;
        } else if !self.is_old(sent) && (is_ecn || self.overloaded()) {
            self.shrink(now);
        }
    }

    fn on_spurious_congestion_event(&mut self) {
        if let Some((size, fast_until)) = self.before.take()
            && self.size < size
        {
            (self.size, self.fast_until) = (size, fast_until);
        }
    }

    fn on_mtu_update(&mut self, new_mtu: u16) {
        self.mtu = new_mtu.into();
        self.size = self.size.max(self.smallest());
    }

    fn window(&self) -> u64 {
        self.size
    }

    fn metrics(&self) -> ControllerMetrics {
        let mut metrics = ControllerMetrics::default();
        metrics.congestion_window = self.size;
        metrics.ssthresh = Some(self.fast_until);
        metrics
    }

    fn clone_box(&self) -> Box<dyn Controller> {
        Box::new(self.clone())
    }

    fn initial_window(&self) -> u64 {
        INITIAL_WINDOW
    }

    fn into_any(self: Box<Self>) -> Box<dyn Any> {
        self
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const MTU: u64 = 1200;
    const SHORT: Duration = Duration::from_millis(6);
    const LONG: Duration = Duration::from_millis(30);

    /// A window after the fast start, with a queue or without.
    fn window(size: u64, round_trip: Duration) -> Window {
        let mut w = Window::new(MTU as u16);
        w.size = size;
        w.fast_until = size;
        w.acknowledged(MTU, round_trip, SHORT);
        w.credit = 0;
        w.size = size;
        w
    }

    fn lose(w: &mut Window, bytes: u64) {
        let now = Instant::now();
        w.on_congestion_event(now, now, false, false, bytes, 0);
    }

    #[test]
    fn single_losses_do_not_slow_down_a_free_network() {
        let mut w = window(300_000, SHORT);
        for _ in 0..20 {
            // One packet in 200.
            w.sample(199 * MTU, 0);
            lose(&mut w, MTU);
        }
        assert_eq!(w.window(), 300_000);
    }

    #[test]
    fn a_loss_while_a_queue_builds_up_slows_down() {
        let mut w = window(300_000, LONG);
        w.sample(1000 * MTU, 0);
        lose(&mut w, MTU);
        assert_eq!(w.window(), 210_000);
    }

    #[test]
    fn heavy_loss_slows_down_without_a_queue() {
        let mut w = window(300_000, SHORT);
        w.sample(100 * MTU, 0);
        lose(&mut w, 10 * MTU);
        assert_eq!(w.window(), 210_000);
    }

    #[test]
    fn slows_down_once_for_losses_from_the_same_time() {
        let mut w = window(300_000, LONG);
        let sent = Instant::now();
        let now = sent + SHORT;
        w.on_congestion_event(now, sent, false, false, MTU, 0);
        w.on_congestion_event(now + SHORT, sent, false, false, MTU, 0);
        assert_eq!(w.window(), 210_000);
        // It was only out of order after all.
        w.on_spurious_congestion_event();
        assert_eq!(w.window(), 300_000);
    }

    #[test]
    fn a_network_signal_counts_and_silence_starts_over() {
        let mut w = window(300_000, SHORT);
        let now = Instant::now();
        w.on_congestion_event(now, now, false, true, 0, 0);
        assert_eq!(w.window(), 210_000);
        w.on_congestion_event(now, now, true, false, MTU, 0);
        assert_eq!(w.window(), 2 * MTU);
    }

    #[test]
    fn grows_slowly_next_to_a_queue_and_faster_without() {
        let mut per_round = [LONG, SHORT].map(|round_trip| {
            let mut w = window(480_000, round_trip);
            let before = w.window();
            for _ in 0..before / MTU {
                w.acknowledged(MTU, round_trip, SHORT);
            }
            w.window() - before
        });
        assert_eq!(per_round[0], MTU, "like others");
        per_round[1] /= MTU;
        assert!((23..=25).contains(&per_round[1]), "{}", per_round[1]);
    }

    #[test]
    fn the_fast_start_ends_when_a_queue_builds_up() {
        let mut w = Window::new(MTU as u16);
        w.acknowledged(12_000, SHORT, SHORT);
        assert_eq!(w.window(), 24_000);
        w.acknowledged(12_000, LONG, SHORT);
        assert_eq!(w.fast_until, 24_000);
        assert!(w.window() < 26_000);
    }

    #[test]
    fn never_gets_smaller_than_two_packets() {
        let mut w = window(MTU * 2, LONG);
        for _ in 0..5 {
            lose(&mut w, MTU);
        }
        assert_eq!(w.window(), 2 * MTU);
    }
}
