//! Finding devices over real multicast on this machine.

use sharelink_net::{DiscoveryKey, EndpointId, Inbound, Medium, Node, PairedDevice, SecretKey};
use std::time::{Duration, Instant};

fn paired(node: &Node, key: &DiscoveryKey) -> PairedDevice {
    PairedDevice {
        id: node.id(),
        name: "peer".into(),
        key: Some(key.clone()),
    }
}

/// Needs multicast between programs on one machine, which is only known to work
/// on Linux. Try it elsewhere with:
/// cargo test -p sharelink-net --test discovery -- --ignored
#[tokio::test(flavor = "multi_thread")]
#[cfg_attr(not(target_os = "linux"), ignore = "needs multicast")]
async fn devices_find_each_other() {
    let start = || Node::start(SecretKey::generate(), true);
    let (a, b, stranger) = (start().await, start().await, start().await);
    let (a, b, stranger) = (a.unwrap(), b.unwrap(), stranger.unwrap());
    let key = DiscoveryKey::from_bytes([7; 32]);
    let limit = Duration::from_secs(15);
    a.set_paired(&[paired(&b, &key)]);

    // It is listed as soon as it announces itself, and not before.
    let (tx, mut reachable) = tokio::sync::mpsc::unbounded_channel::<Vec<EndpointId>>();
    let watcher = a.clone();
    let watching = tokio::spawn(async move {
        let ids = |found: Vec<(EndpointId, Medium)>| found.into_iter().map(|d| d.0).collect();
        let send = |found| drop(tx.send(ids(found)));
        watcher.watch_reachable(send).await;
    });
    assert_eq!(reachable.recv().await, Some(vec![]));
    let (waiter, peer) = (a.clone(), b.id());
    let appears = tokio::spawn(async move { waiter.wait_for(peer).await });
    b.set_paired(&[paired(&a, &key)]);
    let listed = tokio::time::timeout(limit, reachable.recv()).await;
    assert_eq!(listed.expect("not listed"), Some(vec![b.id()]));
    let appeared = tokio::time::timeout(limit, appears).await;
    appeared.expect("not noticed").unwrap();
    watching.abort();

    // A paired device is found without an address.
    let connect = async {
        let result = a.connect(b.id(), &[]).await;
        result.map_err(|e| format!("connecting: {e}"))
    };
    let accept = async {
        let result = b.accept().await.expect("closed").finish().await;
        result.map_err(|e| format!("accepting: {e}"))
    };
    // Ends at the first error, which would otherwise be hidden by the other
    // side, since that waits for ever.
    let start = Instant::now();
    let mut both = Box::pin(async { tokio::try_join!(connect, accept) });
    let result = match tokio::time::timeout(limit, &mut both).await {
        Ok(result) => result.map(|(_, inbound)| inbound),
        Err(_) => {
            // Too late, but the reason is worth waiting for.
            let late = tokio::time::timeout(Duration::from_secs(40), &mut both).await;
            let late = late.map(|result| result.map(|_| "connected"));
            Err(format!("too slow, and then {late:?}"))
        }
    };
    let inbound = result.unwrap_or_else(|e| {
        let (from, to) = (a.addresses(), b.addresses());
        panic!("{e}, after {:?}, from {from:?} to {to:?}", start.elapsed())
    });
    assert!(matches!(inbound, Inbound::Transfer(_)));

    // A stranger who knows the ID does not find it.
    let lost = tokio::time::timeout(limit, stranger.connect(b.id(), &[])).await;
    assert!(!matches!(lost, Ok(Ok(_))), "a stranger found the device");

    // While pairing, everyone sees it, and it disappears again. The list can also
    // hold devices of other test programs, which run at the same time.
    let (tx, mut nearby) = tokio::sync::mpsc::unbounded_channel();
    let (watcher, peer) = (stranger.clone(), b.id());
    tokio::spawn(async move {
        let send = |found: Vec<PairedDevice>| {
            let it = found.into_iter().find(|d| d.id == peer);
            drop(tx.send(it.map(|d| d.name)));
        };
        watcher.watch_nearby(send).await;
    });
    b.announce(Some("My phone"));
    let shown = async { while nearby.recv().await.expect("ended") != Some("My phone".into()) {} };
    let shown = tokio::time::timeout(limit, shown).await;
    shown.expect("not shown");
    b.announce(None);
    let hidden = async { while nearby.recv().await.expect("ended").is_some() {} };
    let hidden = tokio::time::timeout(limit, hidden).await;
    hidden.expect("not hidden");
}
