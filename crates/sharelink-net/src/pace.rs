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
//!
//! A longer round trip alone does not mean a queue, though. The radio of a
//! phone that saves power pauses for 100 ms and more, and packets wait for it
//! on a network that is otherwise free. So a longer round trip never stops the
//! window from growing by itself. The fast start ends only when sending more
//! does not get more through, and later growth does not depend on how long the
//! round trip is. With the earlier rule, a link of 10 MB/s with such pauses
//! carried 1.5 MB/s (`scripts/stages.sh pauses`).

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
/// Without a queue, the window grows by this many packets per round trip.
const GROWTH: u64 = 16;
/// With a longer round trip, it grows by one packet in this time. Others grow
/// by one per round trip, which is too slow if that takes long.
const STEP_TIME: Duration = Duration::from_millis(10);
/// The fast start goes on during longer round trips than this, which a sleeping
/// radio causes. During a shorter delay it waits, since that is more likely a
/// queue, or a receiver that is busy for a moment.
const LONG_DELAY: Duration = Duration::from_millis(25);
/// The fast start ends after this many round trips in a row that did not get
/// at least a quarter more through than the best one before.
const FULL_ROUNDS: u32 = 3;

#[derive(Debug, Clone, Default)]
pub struct LocalNetwork;

impl ControllerFactory for LocalNetwork {
    fn build(self: Arc<Self>, _now: Instant, current_mtu: u16) -> Box<dyn Controller> {
        Box::new(Window::new(current_mtu))
    }
}

/// Whether sending more still gets more through. Used during the fast start.
#[derive(Debug, Clone, Default)]
struct Rounds {
    began: Option<Instant>,
    bytes: u64,
    /// The most bytes per second of any round trip so far.
    best: f64,
    without_gain: u32,
}

impl Rounds {
    /// Returns whether the link is full.
    fn acknowledged(&mut self, now: Instant, bytes: u64, round_trip: Duration) -> bool {
        let began = *self.began.get_or_insert(now);
        self.bytes += bytes;
        let passed = now.saturating_duration_since(began);
        if passed < round_trip || passed.is_zero() {
            return false;
        }
        let speed = self.bytes as f64 / passed.as_secs_f64();
        (self.began, self.bytes) = (Some(now), 0);
        if speed >= self.best * 1.25 {
            self.best = speed;
            self.without_gain = 0;
        } else {
            self.without_gain += 1;
        }
        self.without_gain >= FULL_ROUNDS
    }
}

#[derive(Debug, Clone)]
struct Window {
    mtu: u64,
    /// Bytes that may be on their way.
    size: u64,
    /// Below this, the window doubles every round trip.
    fast_until: u64,
    rounds: Rounds,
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
            rounds: Rounds::default(),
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

    fn acknowledged(&mut self, now: Instant, bytes: u64, round_trip: Duration, shortest: Duration) {
        self.queue = round_trip > shortest + QUEUE_DELAY.max(shortest / 2);
        if self.size < self.fast_until {
            let full = self.rounds.acknowledged(now, bytes, round_trip);
            if !self.queue || (round_trip >= LONG_DELAY && !full) {
                self.size = self.size.saturating_add(bytes);
                return;
            }
            if full {
                // Fast enough. Losses would follow soon.
                self.fast_until = self.size;
            }
        }
        self.credit += bytes;
        let fastest = (self.mtu * GROWTH).min(self.size);
        let step = if self.queue {
            // At least one packet per round trip, which is what others do too.
            let share = STEP_TIME.as_secs_f64() / round_trip.as_secs_f64();
            ((self.size as f64 * share) as u64).clamp(fastest, self.size)
        } else {
            fastest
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
        self.rounds = Rounds::default();
        self.credit = 0;
        self.shrank = Some(now);
        // A new share, so that the same losses do not count twice.
        (self.acked, self.lost) = (0, 0);
    }
}

impl Controller for Window {
    fn on_ack(
        &mut self,
        now: Instant,
        sent: Instant,
        bytes: u64,
        _pn: u64,
        app_limited: bool,
        rtt: &RttEstimator,
    ) {
        self.sample(bytes, 0);
        // Without enough to send, nothing is learned about a larger window.
        if !app_limited && !self.is_old(sent) {
            self.acknowledged(now, bytes, rtt.get(), rtt.min());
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
        w.acknowledged(Instant::now(), MTU, round_trip, SHORT);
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
                w.acknowledged(Instant::now(), MTU, round_trip, SHORT);
            }
            w.window() - before
        });
        // One packet every 10 ms. The third is not quite due yet, since the
        // window has grown meanwhile.
        assert_eq!(per_round[0], 2 * MTU);
        per_round[1] /= MTU;
        assert!((23..=25).contains(&per_round[1]), "{}", per_round[1]);
    }

    #[test]
    fn the_fast_start_ends_when_more_does_not_get_through() {
        let mut w = Window::new(MTU as u16);
        w.acknowledged(Instant::now(), 12_000, SHORT, SHORT);
        assert_eq!(w.window(), 24_000);
        // 100 kB get through in each round trip, whatever is sent.
        rounds(&mut w, 20, LONG, 100_000);
        assert!(w.fast_until < 700_000, "{}", w.fast_until);
        assert!(w.window() < 900_000, "{}", w.window());
    }

    /// Acknowledges a whole window once per round trip, on a link that delivers
    /// at most `limit` bytes in that time.
    fn rounds(w: &mut Window, count: u32, round_trip: Duration, limit: u64) {
        let mut now = Instant::now();
        for _ in 0..count {
            now += round_trip;
            w.acknowledged(now, w.size.min(limit), round_trip, SHORT);
        }
    }

    /// A phone that saves power gets its packets only every 100 ms or so. That
    /// looks like a queue, but sending more still makes it faster.
    #[test]
    fn a_radio_that_pauses_does_not_end_the_fast_start() {
        let mut w = Window::new(MTU as u16);
        w.acknowledged(Instant::now(), MTU, SHORT, SHORT);
        rounds(&mut w, 8, Duration::from_millis(100), u64::MAX);
        assert!(w.window() > 1_000_000, "{}", w.window());
    }

    /// A fast receiver that is busy for a moment delays packets too, but much
    /// less than a sleeping radio. Doubling meanwhile would flood it.
    #[test]
    fn the_fast_start_waits_during_a_short_delay_and_then_goes_on() {
        let mut w = Window::new(MTU as u16);
        w.acknowledged(Instant::now(), 120_000, SHORT, SHORT);
        let before = w.window();
        w.acknowledged(Instant::now(), before, Duration::from_millis(15), SHORT);
        assert!(w.window() <= before + 2 * MTU, "{}", w.window());
        let before = w.window();
        w.acknowledged(Instant::now(), before, SHORT, SHORT);
        assert_eq!(w.window(), 2 * before);
    }

    /// What got through before a break says nothing about the time after it.
    #[test]
    fn the_fast_start_after_a_break_is_not_judged_by_the_time_before() {
        let mut w = Window::new(MTU as u16);
        let mut now = Instant::now();
        for _ in 0..20 {
            now += LONG;
            w.acknowledged(now, w.size.min(100_000), LONG, SHORT);
        }
        w.on_congestion_event(now, now, true, false, MTU, 0);
        assert_eq!(w.window(), 2 * MTU);
        for _ in 0..5 {
            now += LONG;
            w.acknowledged(now, w.size, LONG, SHORT);
        }
        assert_eq!(w.window(), 2 * MTU * 32, "doubles each time");
    }

    #[test]
    fn a_long_round_trip_does_not_slow_down_the_growth() {
        let grown = [20, 200].map(|ms| {
            let mut w = window(3_000_000, LONG);
            rounds(
                &mut w,
                2000 / ms,
                Duration::from_millis(ms.into()),
                u64::MAX,
            );
            w.window() - 3_000_000
        });
        assert!(grown[1] >= grown[0], "{grown:?}");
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
