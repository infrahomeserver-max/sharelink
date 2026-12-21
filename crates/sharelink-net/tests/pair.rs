//! Pairing between two nodes, with and without an attacker.

use sharelink_net::{
    Connection, Error, Inbound, Invite, Node, PairRequest, SecretKey, answer_pairing, pair_by_code,
    pair_by_link,
};
use std::net::SocketAddr;
use std::sync::Mutex;

async fn node() -> Node {
    let node = Node::start(SecretKey::generate(), false).await.unwrap();
    node.allow_pairing(true);
    node
}

async fn link(from: &Node, to: &Node) -> (Connection, Connection) {
    let sockets = to.sockets();
    let port = sockets.iter().find(|s| s.is_ipv4()).unwrap().port();
    let addrs = [SocketAddr::from(([127, 0, 0, 1], port))];
    let accept = async { to.accept().await.unwrap().finish().await.unwrap() };
    let (out, inc) = tokio::join!(from.connect_to_pair(to.id(), &addrs), accept);
    match inc {
        Inbound::Pairing(conn) => (out.unwrap(), conn),
        Inbound::Transfer(_) => panic!("expected pairing"),
    }
}

async fn yes(_: PairRequest) -> bool {
    true
}

async fn no(_: PairRequest) -> bool {
    false
}

#[tokio::test(flavor = "multi_thread")]
async fn pairing_by_link_works_once() {
    let (a, b) = (node().await, node().await);
    let invite = Invite::new(b.id(), vec![]).unwrap();
    let open = invite.open();

    let (out, inc) = link(&a, &b).await;
    let (ours, theirs) = tokio::join!(
        pair_by_link(&out, a.id(), "laptop", &invite),
        answer_pairing(&inc, b.id(), "phone", Some(&open), yes)
    );
    let (ours, theirs) = (ours.unwrap(), theirs.unwrap());
    assert_eq!((ours.id, ours.name.as_str()), (b.id(), "phone"));
    assert_eq!((theirs.id, theirs.name.as_str()), (a.id(), "laptop"));
    assert!(ours.key.is_some() && ours.key == theirs.key);

    let (out, inc) = link(&a, &b).await;
    let (ours, theirs) = tokio::join!(
        pair_by_link(&out, a.id(), "laptop", &invite),
        answer_pairing(&inc, b.id(), "phone", Some(&open), yes)
    );
    assert!(ours.is_err() && theirs.is_err(), "the link was used twice");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_wrong_secret_fails_without_using_up_the_link() {
    let (a, b) = (node().await, node().await);
    let invite = Invite::new(b.id(), vec![]).unwrap();
    let guess = Invite::new(b.id(), vec![]).unwrap();
    let open = invite.open();
    for (attempt, works) in [(&guess, false), (&invite, true)] {
        let (out, inc) = link(&a, &b).await;
        let (ours, theirs) = tokio::join!(
            pair_by_link(&out, a.id(), "a", attempt),
            answer_pairing(&inc, b.id(), "b", Some(&open), yes)
        );
        assert_eq!((ours.is_ok(), theirs.is_ok()), (works, works));
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_link_is_refused_when_none_is_shown_or_the_user_declines() {
    let (a, b) = (node().await, node().await);
    let invite = Invite::new(b.id(), vec![]).unwrap();
    let (out, inc) = link(&a, &b).await;
    let (ours, theirs) = tokio::join!(
        pair_by_link(&out, a.id(), "a", &invite),
        answer_pairing(&inc, b.id(), "b", None, yes)
    );
    assert!(ours.is_err() && theirs.is_err());

    let open = invite.open();
    let (out, inc) = link(&a, &b).await;
    let (ours, theirs) = tokio::join!(
        pair_by_link(&out, a.id(), "a", &invite),
        answer_pairing(&inc, b.id(), "b", Some(&open), no)
    );
    assert!(matches!(ours, Err(Error::Rejected(_))), "{ours:?}");
    assert!(matches!(theirs, Err(Error::Rejected(_))), "{theirs:?}");
}

#[tokio::test(flavor = "multi_thread")]
async fn both_screens_show_the_same_code() {
    let (a, b) = (node().await, node().await);
    let codes = Mutex::new(Vec::new());
    let note = |r: PairRequest| {
        codes.lock().unwrap().push(r.code.unwrap());
        async { true }
    };
    let (out, inc) = link(&a, &b).await;
    let (ours, theirs) = tokio::join!(
        pair_by_code(&out, a.id(), "a", note),
        answer_pairing(&inc, b.id(), "b", None, note)
    );
    let (ours, theirs) = (ours.unwrap(), theirs.unwrap());
    assert_eq!((ours.id, theirs.id), (b.id(), a.id()));
    assert!(ours.key.is_some() && ours.key == theirs.key);

    // Pairing again gives a new key.
    let (out, inc) = link(&a, &b).await;
    let (again, _) = tokio::join!(
        pair_by_code(&out, a.id(), "a", yes),
        answer_pairing(&inc, b.id(), "b", None, yes)
    );
    assert_ne!(again.unwrap().key, ours.key);

    let codes = codes.into_inner().unwrap();
    assert_eq!(codes.len(), 2);
    assert_eq!(codes[0], codes[1]);
    assert_eq!(codes[0].len(), 7);
}

#[tokio::test(flavor = "multi_thread")]
async fn one_user_declining_stops_both() {
    for a_agrees in [true, false] {
        let (a, b) = (node().await, node().await);
        let (out, inc) = link(&a, &b).await;
        let (ours, theirs) = tokio::join!(
            pair_by_code(&out, a.id(), "a", |_| async { a_agrees }),
            answer_pairing(&inc, b.id(), "b", None, |_| async { !a_agrees })
        );
        assert!(ours.is_err() && theirs.is_err());
    }
}

/// Copies everything in one direction between two streams.
async fn forward(mut from: iroh::endpoint::RecvStream, mut to: iroh::endpoint::SendStream) {
    while let Ok(Some(chunk)) = from.read_chunk(64 * 1024).await {
        if to.write_chunk(chunk).await.is_err() {
            return;
        }
    }
    let _ = to.finish();
}

#[tokio::test(flavor = "multi_thread")]
async fn an_attacker_in_the_middle_changes_the_codes() {
    let (a, b, attacker) = (node().await, node().await, node().await);
    // A believes the attacker is B, and B believes the attacker is A.
    let (a_out, m_in) = link(&a, &attacker).await;
    let (m_out, b_in) = link(&attacker, &b).await;
    let relay = async {
        let (a_tx, a_rx) = m_in.accept_bi().await.unwrap();
        let (b_tx, b_rx) = m_out.open_bi().await.unwrap();
        tokio::join!(forward(a_rx, b_tx), forward(b_rx, a_tx));
    };
    let codes = Mutex::new(Vec::new());
    let note = |r: PairRequest| {
        codes.lock().unwrap().push(r.code);
        async { false }
    };
    let users = async {
        tokio::join!(
            pair_by_code(&a_out, a.id(), "a", note),
            answer_pairing(&b_in, b.id(), "b", None, note)
        )
    };
    let (ours, theirs) = tokio::select! {
        result = users => result,
        _ = async { relay.await; std::future::pending::<()>().await } => unreachable!(),
    };
    // B checks the commitment, which names A, so it stops before any code.
    assert!(ours.is_err() && theirs.is_err());
    let codes = codes.into_inner().unwrap();
    assert!(codes.len() < 2 || codes[0] != codes[1]);
}

#[tokio::test(flavor = "multi_thread")]
async fn pairing_is_refused_unless_allowed() {
    let (a, b) = (node().await, node().await);
    b.allow_pairing(false);
    let sockets = b.sockets();
    let port = sockets.iter().find(|s| s.is_ipv4()).unwrap().port();
    let addrs = [SocketAddr::from(([127, 0, 0, 1], port))];
    let accept = async { b.accept().await.unwrap().finish().await };
    let (out, inc) = tokio::join!(a.connect_to_pair(b.id(), &addrs), accept);
    assert!(out.is_err() && inc.is_err());
}
