//! How a connection runs: over Wi-Fi or a cable, to which address, and how well.
//!
//! Only this device's side is known. The other one may use something else.

use crate::limit::{Limit, LimitWatch};
use crate::send::NetworkReport;
use iroh::TransportAddr;
use iroh::endpoint::{Connection, LocalTransportAddr};
use netdev::interface::types::InterfaceType;
use std::collections::BTreeSet;
use std::convert::Infallible;
use std::net::{IpAddr, SocketAddr};
use std::time::Duration;
use tokio::time::{Instant, MissedTickBehavior, interval};

/// How often a connection is looked at. Reads only what iroh knows already, and
/// sends nothing.
const LOOK_EVERY: Duration = Duration::from_secs(1);
/// How long the list of network interfaces is used before it is read again.
const NETWORKS_KEPT: Duration = Duration::from_secs(30);

/// What this device uses to reach another one.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Medium {
    Wifi,
    Cable,
    /// Something else, or not certain. Virtual adapters and VPNs are here too.
    #[default]
    Unknown,
}

/// How a connection runs at the moment.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Link {
    pub medium: Medium,
    /// The other device. Only for the screen, never for a log.
    pub address: SocketAddr,
    /// Its loss counts only what this device sent.
    pub report: NetworkReport,
    /// The shortest round trip seen. If the current one is much longer, packets
    /// wait somewhere, or a radio sleeps.
    pub shortest: Duration,
    /// Bytes per second since the last look, in the direction with more. Counts
    /// whole packets, also repeated ones. None at the first look.
    pub speed: Option<u64>,
    /// Seen from this device.
    pub limit: Limit,
}

/// This device's addresses, each with the length of its network part.
#[derive(Debug, Default)]
pub(crate) struct Networks(Vec<(IpAddr, u8, Medium)>);

impl Networks {
    async fn read() -> Self {
        // Asks the system, which can take a moment.
        let read = tokio::task::spawn_blocking(|| {
            let mut all = Vec::new();
            for interface in netdev::get_interfaces() {
                let medium = medium(interface.if_type, interface.is_physical());
                let nets = interface.ip_addrs_with_prefix();
                all.extend(nets.iter().map(|n| (n.addr(), n.prefix_len(), medium)));
            }
            Self(all)
        });
        read.await.unwrap_or_default()
    }

    /// The medium of the interface with this address.
    fn at(&self, local: IpAddr) -> Medium {
        let found = self.0.iter().find(|(addr, ..)| *addr == local);
        found.map_or(Medium::Unknown, |(.., medium)| *medium)
    }

    /// The medium that leads to a device in one of our networks. Unknown if
    /// several could.
    pub(crate) fn towards(&self, addrs: &BTreeSet<SocketAddr>) -> Medium {
        let near = |(own, prefix, _): &&(IpAddr, u8, Medium)| {
            addrs.iter().any(|a| same_network(*own, a.ip(), *prefix))
        };
        let mut found = self.0.iter().filter(near).map(|(.., medium)| *medium);
        let first = found.next().unwrap_or_default();
        if found.all(|m| m == first) {
            first
        } else {
            Medium::Unknown
        }
    }
}

/// The devices that lead out of this device's networks: a router, or the phone
/// whose hotspot this is. Only asks the system, and sends nothing.
pub async fn gateways() -> Vec<IpAddr> {
    let read = tokio::task::spawn_blocking(|| {
        let of_all = netdev::get_interfaces().into_iter();
        let mut found: Vec<IpAddr> = of_all
            .filter_map(|interface| interface.gateway)
            .flat_map(|gateway| gateway.ipv4)
            .map(IpAddr::V4)
            .collect();
        found.sort_unstable();
        found.dedup();
        found
    });
    read.await.unwrap_or_default()
}

/// Keeps the list of interfaces for a while.
#[derive(Debug, Default)]
pub(crate) struct NetworkCache {
    networks: Networks,
    read: Option<Instant>,
}

impl NetworkCache {
    pub(crate) async fn get(&mut self) -> &Networks {
        if self.read.is_none_or(|t| t.elapsed() >= NETWORKS_KEPT) {
            self.networks = Networks::read().await;
            self.read = Some(Instant::now());
        }
        &self.networks
    }
}

fn medium(kind: InterfaceType, physical: bool) -> Medium {
    use InterfaceType as T;
    match kind {
        T::Wireless80211 | T::PeerToPeerWireless => Medium::Wifi,
        // Virtual machines and containers have adapters that look like cables.
        T::Ethernet | T::FastEthernetT | T::FastEthernetFx | T::GigabitEthernet if physical => {
            Medium::Cable
        }
        _ => Medium::Unknown,
    }
}

fn same_network(a: IpAddr, b: IpAddr, prefix: u8) -> bool {
    // The bits after the prefix may differ.
    let (different, bits) = match (a, b) {
        (IpAddr::V4(a), IpAddr::V4(b)) => (u128::from(a.to_bits() ^ b.to_bits()), 32),
        (IpAddr::V6(a), IpAddr::V6(b)) => (a.to_bits() ^ b.to_bits(), 128),
        _ => return false,
    };
    let free = u32::saturating_sub(bits, prefix.into());
    different.checked_shr(free).unwrap_or(0) == 0
}

/// The path in use: the other device's address, and our own if it is known.
fn path(conn: &Connection) -> Option<(SocketAddr, Option<IpAddr>)> {
    let paths = conn.paths();
    let path = paths.iter().find(|path| path.is_selected())?;
    let TransportAddr::Ip(remote) = path.remote_addr() else {
        return None;
    };
    let local = match path.local_addr() {
        LocalTransportAddr::Ip(ip) => ip.map(|ip| ip.to_canonical()),
        _ => None,
    };
    let remote = SocketAddr::new(remote.ip().to_canonical(), remote.port());
    Some((remote, local))
}

/// Reports how a connection runs, now and every second, also when its path
/// changes. Never ends, so run it next to the transfer.
pub async fn watch_link(conn: &Connection, mut on_look: impl FnMut(Link)) -> Infallible {
    let mut known: Option<(IpAddr, Medium)> = None;
    let mut look = interval(LOOK_EVERY);
    look.set_missed_tick_behavior(MissedTickBehavior::Delay);
    let mut shortest = Duration::MAX;
    let mut waits = LimitWatch::default();
    let mut before: Option<(Instant, [u64; 2])> = None;
    loop {
        look.tick().await;
        let Some((address, local)) = path(conn) else {
            continue;
        };
        let medium = match (local, known) {
            (None, _) => Medium::Unknown,
            (Some(local), Some((before, medium))) if local == before => medium,
            (Some(local), _) => {
                let medium = Networks::read().await.at(local);
                known = Some((local, medium));
                medium
            }
        };
        let report = NetworkReport::new(conn);
        shortest = shortest.min(report.round_trip);
        let stats = conn.stats();
        let (now, bytes) = (Instant::now(), [stats.udp_tx.bytes, stats.udp_rx.bytes]);
        let (speed, limit) = match before.replace((now, bytes)) {
            Some((then, old)) => {
                let passed = now - then;
                let moved = bytes.iter().zip(old).map(|(b, old)| b.saturating_sub(old));
                let most = moved.max().unwrap_or(0) as f64;
                let speed = (most / passed.as_secs_f64().max(1e-3)) as u64;
                (Some(speed), waits.look(conn, passed))
            }
            None => (None, Limit::Unclear),
        };
        on_look(Link {
            medium,
            address,
            report,
            shortest,
            speed,
            limit,
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(text: &str) -> IpAddr {
        text.parse().unwrap()
    }

    fn addrs(all: &[&str]) -> BTreeSet<SocketAddr> {
        all.iter().map(|a| a.parse().unwrap()).collect()
    }

    #[test]
    fn only_real_hardware_counts_as_a_cable() {
        assert_eq!(medium(InterfaceType::Wireless80211, true), Medium::Wifi);
        assert_eq!(medium(InterfaceType::Ethernet, true), Medium::Cable);
        assert_eq!(medium(InterfaceType::Ethernet, false), Medium::Unknown);
        assert_eq!(medium(InterfaceType::Tunnel, true), Medium::Unknown);
    }

    #[test]
    fn networks_are_compared_up_to_the_prefix() {
        let same = |a, b, prefix| same_network(ip(a), ip(b), prefix);
        assert!(same("192.168.1.5", "192.168.1.200", 24));
        assert!(!same("192.168.1.5", "192.168.2.5", 24));
        assert!(same("192.168.1.5", "192.168.2.5", 16));
        assert!(!same("10.0.0.1", "10.0.0.2", 32));
        assert!(same("fd00::1", "fd00::2", 64));
        assert!(!same("fd00::1", "fd00:0:0:1::2", 64));
        assert!(!same("10.0.0.1", "fd00::1", 0));
        // Odd values from the system must not panic.
        assert!(same("10.0.0.1", "99.0.0.2", 0));
        assert!(!same("10.0.0.1", "10.0.0.2", 255));
        assert!(same("fd00::1", "aa00::2", 0));
    }

    #[test]
    fn an_uncertain_medium_is_not_guessed() {
        let networks = Networks(vec![
            (ip("192.168.1.5"), 24, Medium::Wifi),
            (ip("10.0.0.5"), 24, Medium::Cable),
        ]);
        assert_eq!(networks.at(ip("10.0.0.5")), Medium::Cable);
        assert_eq!(networks.at(ip("10.0.0.6")), Medium::Unknown);
        let towards = |all: &[&str]| networks.towards(&addrs(all));
        assert_eq!(towards(&["192.168.1.9:1"]), Medium::Wifi);
        assert_eq!(towards(&["10.0.0.9:1", "172.16.0.1:1"]), Medium::Cable);
        assert_eq!(towards(&["192.168.1.9:1", "10.0.0.9:1"]), Medium::Unknown);
        assert_eq!(towards(&["172.16.0.1:1"]), Medium::Unknown);
        assert_eq!(towards(&[]), Medium::Unknown);
    }
}
