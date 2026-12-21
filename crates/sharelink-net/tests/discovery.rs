//! Finding devices over real multicast on this machine.

use sharelink_net::{DiscoveryKey, Inbound, Node, PairedDevice, SecretKey};
use std::sync::mpsc;
use std::time::Duration;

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
    a.set_paired(&[paired(&b, &key)]);
    b.set_paired(&[paired(&a, &key)]);

    // A paired device is found without an address.
    let limit = Duration::from_secs(15);
    let accept = async { b.accept().await.unwrap().finish().await.unwrap() };
    let both = async { tokio::join!(a.connect(b.id(), &[]), accept) };
    let (out, inbound) = tokio::time::timeout(limit, both).await.expect("not found");
    out.unwrap();
    assert!(matches!(inbound, Inbound::Transfer(_)));

    // A stranger who knows the ID does not find it.
    let lost = tokio::time::timeout(limit, stranger.connect(b.id(), &[])).await;
    assert!(!matches!(lost, Ok(Ok(_))), "a stranger found the device");

    // While pairing, everyone sees it, and it disappears again.
    let (tx, rx) = mpsc::channel();
    let watcher = stranger.clone();
    tokio::spawn(async move {
        let send = |found: Vec<PairedDevice>| drop(tx.send(found));
        watcher.watch_nearby(send).await;
    });
    b.announce(Some("My phone"));
    let next = |rx: mpsc::Receiver<Vec<PairedDevice>>| {
        tokio::task::spawn_blocking(move || (rx.recv_timeout(limit), rx))
    };
    let (shown, rx) = next(rx).await.unwrap();
    let shown = shown.expect("not shown");
    assert_eq!((shown[0].id, shown[0].name.as_str()), (b.id(), "My phone"));
    b.announce(None);
    let (hidden, _) = next(rx).await.unwrap();
    assert_eq!(hidden.expect("not hidden"), []);
}
