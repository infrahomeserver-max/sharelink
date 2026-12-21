//! Pairing between two nodes, with and without an attacker.

use sharelink_net::{
    Connection, Error, Inbound, Invite, Names, Node, PairRequest, SecretKey, answer_pairing,
    pair_by_code, pair_by_link, temporary_name,
};
use sharelink_proto::{PairBody, PairValue, encode_pairing};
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
        answer_pairing(&inc, b.id(), Names::same("phone"), Some(&open), yes)
    );
    let (ours, theirs) = (ours.unwrap(), theirs.unwrap());
    assert_eq!((ours.id, ours.name.as_str()), (b.id(), "phone"));
    assert_eq!((theirs.id, theirs.name.as_str()), (a.id(), "laptop"));
    assert!(ours.key.is_some() && ours.key == theirs.key);

    let (out, inc) = link(&a, &b).await;
    let (ours, theirs) = tokio::join!(
        pair_by_link(&out, a.id(), "laptop", &invite),
        answer_pairing(&inc, b.id(), Names::same("phone"), Some(&open), yes)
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
            answer_pairing(&inc, b.id(), Names::same("b"), Some(&open), yes)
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
        answer_pairing(&inc, b.id(), Names::same("b"), None, yes)
    );
    assert!(ours.is_err() && theirs.is_err());

    let open = invite.open();
    let (out, inc) = link(&a, &b).await;
    let (ours, theirs) = tokio::join!(
        pair_by_link(&out, a.id(), "a", &invite),
        answer_pairing(&inc, b.id(), Names::same("b"), Some(&open), no)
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
        pair_by_code(&out, a.id(), Names::same("a"), note),
        answer_pairing(&inc, b.id(), Names::same("b"), None, note)
    );
    let (ours, theirs) = (ours.unwrap(), theirs.unwrap());
    assert_eq!((ours.id, theirs.id), (b.id(), a.id()));
    assert!(ours.key.is_some() && ours.key == theirs.key);

    // Pairing again gives a new key.
    let (out, inc) = link(&a, &b).await;
    let (again, _) = tokio::join!(
        pair_by_code(&out, a.id(), Names::same("a"), yes),
        answer_pairing(&inc, b.id(), Names::same("b"), None, yes)
    );
    assert_ne!(again.unwrap().key, ours.key);

    let codes = codes.into_inner().unwrap();
    assert_eq!(codes.len(), 2);
    assert_eq!(codes[0], codes[1]);
    assert_eq!(codes[0].len(), 7);
}

#[tokio::test(flavor = "multi_thread")]
async fn real_names_are_told_only_after_both_users_agree() {
    let names = |shown, real| Names { shown, real };
    for agree in [true, false] {
        let (a, b) = (node().await, node().await);
        let seen = Mutex::new(Vec::new());
        let note = |r: PairRequest| {
            seen.lock().unwrap().push(r.device.name);
            async move { agree }
        };
        let (out, inc) = link(&a, &b).await;
        let (ours, theirs) = tokio::join!(
            pair_by_code(&out, a.id(), names("Red Fox 1", "Anna's laptop"), note),
            answer_pairing(
                &inc,
                b.id(),
                names("Blue Owl 2", "Anna's phone"),
                None,
                note
            )
        );
        let mut seen = seen.into_inner().unwrap();
        seen.sort();
        assert!(seen.iter().all(|n| n == "Red Fox 1" || n == "Blue Owl 2"));
        assert_eq!((ours.is_ok(), theirs.is_ok()), (agree, agree));
        if let (Ok(ours), Ok(theirs)) = (ours, theirs) {
            assert_eq!(seen, ["Blue Owl 2", "Red Fox 1"]);
            assert_eq!(ours.name, "Anna's phone");
            assert_eq!(theirs.name, "Anna's laptop");
        }
    }
}

/// Versions before 2026-12-21 sent the real name in every message.
#[tokio::test(flavor = "multi_thread")]
async fn devices_without_temporary_names_can_still_pair() {
    let new = Names {
        shown: "Red Fox 1",
        real: "new",
    };
    for (first, second) in [(new, Names::same("old")), (Names::same("old"), new)] {
        let (a, b) = (node().await, node().await);
        let (out, inc) = link(&a, &b).await;
        let (ours, theirs) = tokio::join!(
            pair_by_code(&out, a.id(), first, yes),
            answer_pairing(&inc, b.id(), second, None, yes)
        );
        assert_eq!(ours.unwrap().name, second.real);
        assert_eq!(theirs.unwrap().name, first.real);
    }
}

/// Reads until the other side ends the stream or connection.
async fn read_all(mut rx: iroh::endpoint::RecvStream) -> String {
    let mut all = Vec::new();
    while let Ok(Some(chunk)) = rx.read_chunk(64 * 1024).await {
        all.extend_from_slice(&chunk);
    }
    String::from_utf8_lossy(&all).into_owned()
}

#[tokio::test(flavor = "multi_thread")]
async fn a_stranger_never_receives_the_real_name() {
    let names = Names {
        shown: "Red Fox 1",
        real: "Anna's laptop",
    };
    let message = |kind: fn(PairValue) -> PairBody| {
        let value = vec![7; 32];
        let name = "stranger".into();
        encode_pairing(kind(PairValue { name, value })).unwrap()
    };
    let (a, stranger) = (node().await, node().await);

    // Our user agrees, but the stranger stops instead of confirming.
    let (out, inc) = link(&a, &stranger).await;
    let answers = async {
        let (mut tx, rx) = inc.accept_bi().await.unwrap();
        tx.write_all(&message(PairBody::Nonce)).await.unwrap();
        tx.write_all(&message(PairBody::Abort)).await.unwrap();
        read_all(rx).await
    };
    let (ours, seen) = tokio::join!(pair_by_code(&out, a.id(), names, yes), answers);
    assert!(ours.is_err());
    assert!(seen.contains("Red Fox 1") && !seen.contains("Anna"));

    // The stranger connects to us, by code and with a guessed link.
    for kind in [
        PairBody::Commit as fn(PairValue) -> PairBody,
        PairBody::Link,
    ] {
        let invite = Invite::new(a.id(), vec![]).unwrap().open();
        let (out, inc) = link(&stranger, &a).await;
        let asks = async {
            let (mut tx, rx) = out.open_bi().await.unwrap();
            tx.write_all(&message(kind)).await.unwrap();
            tx.finish().unwrap();
            read_all(rx).await
        };
        let ours = answer_pairing(&inc, a.id(), names, Some(&invite), yes);
        let (ours, seen) = tokio::join!(ours, asks);
        assert!(ours.is_err());
        assert!(!seen.contains("Anna"));
    }

    // Declining does not tell it either.
    let (out, inc) = link(&stranger, &a).await;
    let invite = Invite::new(a.id(), vec![]).unwrap();
    let open = invite.open();
    let (theirs, ours) = tokio::join!(
        pair_by_link(&out, stranger.id(), "stranger", &invite),
        answer_pairing(&inc, a.id(), names, Some(&open), no)
    );
    assert!(theirs.is_err() && ours.is_err());
}

#[test]
fn temporary_names_vary() {
    let names: std::collections::BTreeSet<String> =
        (0..50).map(|_| temporary_name().unwrap()).collect();
    assert!(names.len() > 40);
    assert!(names.iter().all(|n| n.split(' ').count() == 3));
}

#[tokio::test(flavor = "multi_thread")]
async fn one_user_declining_stops_both() {
    for a_agrees in [true, false] {
        let (a, b) = (node().await, node().await);
        let (out, inc) = link(&a, &b).await;
        let (ours, theirs) = tokio::join!(
            pair_by_code(&out, a.id(), Names::same("a"), |_| async { a_agrees }),
            answer_pairing(&inc, b.id(), Names::same("b"), None, |_| async {
                !a_agrees
            })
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
            pair_by_code(&a_out, a.id(), Names::same("a"), note),
            answer_pairing(&b_in, b.id(), Names::same("b"), None, note)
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
