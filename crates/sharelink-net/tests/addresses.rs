//! Measures connecting over each kind of address that this machine has. Only
//! useful where there is a network, so it runs in CI:
//! cargo test -p sharelink-net --test addresses -- --ignored --nocapture

#![cfg(target_os = "linux")]

use sharelink_net::{DiscoveryKey, Node, PairedDevice, SecretKey, peer_addresses};
use std::collections::BTreeMap;
use std::fs;
use std::net::{Ipv6Addr, SocketAddr, SocketAddrV6};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

const ROUNDS: usize = 100;
/// Far more than a connection on one machine takes.
const LIMIT: Duration = Duration::from_secs(4);

/// Link-local addresses, with the number of their interface.
fn link_local() -> Vec<(Ipv6Addr, u32)> {
    let text = fs::read_to_string("/proc/net/if_inet6").unwrap_or_default();
    let parse = |line: &str| {
        let mut parts = line.split_whitespace();
        let ip = u128::from_str_radix(parts.next()?, 16).ok()?;
        let index = u32::from_str_radix(parts.next()?, 16).ok()?;
        Some((Ipv6Addr::from(ip), index))
    };
    let all = text.lines().filter_map(parse);
    all.filter(|(ip, _)| ip.is_unicast_link_local()).collect()
}

fn paired(node: &Node, key: &DiscoveryKey) -> PairedDevice {
    PairedDevice {
        id: node.id(),
        name: "peer".into(),
        key: Some(key.clone()),
    }
}

/// Which addresses the connection was given.
#[derive(Clone, Copy)]
enum Given {
    V4,
    LinkLocal,
    Both,
    /// None: it has to find them.
    Discovery,
}

async fn round(given: Given) -> String {
    let mdns = matches!(given, Given::Discovery);
    let start = || Node::start(SecretKey::generate(), mdns);
    let (a, b) = (start().await.unwrap(), start().await.unwrap());
    let key = DiscoveryKey::from_bytes([7; 32]);
    a.set_paired(&[paired(&b, &key)]);
    b.set_paired(&[paired(&a, &key)]);

    let v4 = b.addresses().into_iter().filter(SocketAddr::is_ipv4);
    let port6 = b.sockets().iter().find(|s| s.is_ipv6()).map(|s| s.port());
    let v6 = link_local()
        .into_iter()
        .filter_map(|(ip, scope)| Some(SocketAddrV6::new(ip, port6?, 0, scope).into()));
    let addrs: Vec<SocketAddr> = match given {
        Given::V4 => v4.collect(),
        Given::LinkLocal => v6.collect(),
        Given::Both => v4.chain(v6).collect(),
        Given::Discovery => Vec::new(),
    };
    let arrived = AtomicBool::new(false);
    let accept = async {
        let attempt = b.accept().await.unwrap();
        arrived.store(true, Ordering::Relaxed);
        attempt.finish().await.map_err(|e| format!("accept: {e}"))
    };
    let connect = async {
        let result = a.connect(b.id(), &addrs).await;
        result.map_err(|e| format!("connect: {e}"))
    };
    let both = async { tokio::try_join!(connect, accept) };
    match tokio::time::timeout(LIMIT, both).await {
        Ok(Ok((conn, _))) => {
            let used = peer_addresses(&conn);
            let kind = |v4: bool| used.iter().any(|a| a.is_ipv4() == v4);
            format!("connected, IPv4 {}, IPv6 {}", kind(true), kind(false))
        }
        Ok(Err(e)) => e,
        Err(_) => format!(
            "NO CONNECTION, arrived at the other side: {}",
            arrived.load(Ordering::Relaxed)
        ),
    }
}

#[tokio::test(flavor = "multi_thread")]
#[ignore = "a measurement for CI"]
async fn connecting_over_each_kind_of_address() {
    println!("link-local addresses: {:?}", link_local());
    let kinds = [
        ("IPv4", Given::V4),
        ("link-local", Given::LinkLocal),
        ("both", Given::Both),
        ("discovery", Given::Discovery),
    ];
    for (label, given) in kinds {
        if link_local().is_empty() && matches!(given, Given::LinkLocal) {
            continue;
        }
        let mut results = BTreeMap::new();
        for _ in 0..ROUNDS {
            *results.entry(round(given).await).or_insert(0) += 1;
        }
        println!("{label}: {results:#?}");
    }
}
