//! Pairing: two devices learn and confirm each other's keys.
//! See `docs/SPEC.md`, section 5.
//!
//! The connection already proves that each side holds the key for its ID. What
//! pairing adds is proof that the ID belongs to the device the user means.

use crate::control::read_frame;
use crate::{Connection, DiscoveryKey, EndpointId, Error, Result};
use iroh::endpoint::{RecvStream, SendStream};
use sharelink_proto::{PairBody, PairValue, decode_pairing, encode_pairing};
use std::fmt;
use std::future::Future;
use std::net::SocketAddr;
use std::str::FromStr;
use std::sync::Mutex;
use std::time::{Duration, Instant};

const TIME_LIMIT: Duration = Duration::from_secs(120);
const INVITE_LIFETIME: Duration = Duration::from_secs(300);
const LINK_PREFIX: &str = "sharelink://pair/1/";
const MAX_NAME: usize = 64;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairedDevice {
    pub id: EndpointId,
    pub name: String,
    /// For finding each other. Missing for devices that are only nearby, and
    /// for those paired before there were such keys.
    pub key: Option<DiscoveryKey>,
}

/// What the user is asked to confirm.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairRequest {
    pub device: PairedDevice,
    /// Must be the same on both screens. `None` when pairing by link.
    pub code: Option<String>,
}

/// What this device calls itself while pairing.
#[derive(Clone, Copy)]
pub struct Names<'a> {
    /// Seen by anyone who connects, so it should say nothing about the user.
    pub shown: &'a str,
    /// Sent only once both users have agreed.
    pub real: &'a str,
}

impl<'a> Names<'a> {
    pub fn same(name: &'a str) -> Self {
        Self {
            shown: name,
            real: name,
        }
    }
}

/// A random name to show while pairing, such as "Blue Falcon 42". It only
/// helps to pick the right device from a list, and proves nothing.
pub fn temporary_name() -> Result<String> {
    const FIRST: [&str; 16] = [
        "Amber", "Blue", "Brave", "Bright", "Calm", "Coral", "Golden", "Green", "Happy", "Jolly",
        "Lucky", "Quick", "Quiet", "Red", "Silver", "Sunny",
    ];
    const SECOND: [&str; 16] = [
        "Badger", "Beaver", "Dolphin", "Falcon", "Fox", "Heron", "Koala", "Lynx", "Otter", "Owl",
        "Panda", "Puffin", "Rabbit", "Robin", "Tiger", "Turtle",
    ];
    let [first, second, number] = random()?;
    let first = FIRST[usize::from(first) % FIRST.len()];
    let second = SECOND[usize::from(second) % SECOND.len()];
    Ok(format!("{first} {second} {}", 10 + number % 90))
}

/// The content of a pairing link or QR code. Whoever has it can ask to pair,
/// so it is never logged, and has no `Debug`.
#[derive(Clone)]
pub struct Invite {
    pub id: EndpointId,
    pub addrs: Vec<SocketAddr>,
    secret: [u8; 16],
}

impl Invite {
    pub fn new(id: EndpointId, addrs: Vec<SocketAddr>) -> Result<Self> {
        let secret = random()?;
        Ok(Self { id, addrs, secret })
    }

    /// Keeps the secret for checking answers. It works once, for 5 minutes.
    pub fn open(&self) -> OpenInvite {
        OpenInvite(Mutex::new(Some((self.secret, Instant::now()))))
    }
}

impl fmt::Display for Invite {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{LINK_PREFIX}{}/", self.id)?;
        for byte in self.secret {
            write!(f, "{byte:02x}")?;
        }
        for (i, addr) in self.addrs.iter().enumerate() {
            write!(f, "{}{addr}", if i == 0 { '/' } else { ',' })?;
        }
        Ok(())
    }
}

impl FromStr for Invite {
    type Err = &'static str;

    fn from_str(s: &str) -> std::result::Result<Self, Self::Err> {
        const BAD: &str = "this is not a valid pairing link";
        let mut parts = s.trim().strip_prefix(LINK_PREFIX).ok_or(BAD)?.split('/');
        let id = parts.next().and_then(|p| p.parse().ok()).ok_or(BAD)?;
        let hex = parts.next().ok_or(BAD)?;
        if hex.len() != 32 || !hex.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(BAD);
        }
        let mut secret = [0; 16];
        for (i, byte) in secret.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&hex[2 * i..2 * i + 2], 16).map_err(|_| BAD)?;
        }
        let addrs = match parts.next() {
            Some(list) => list
                .split(',')
                .take(16)
                .map(|a| a.parse().map_err(|_| BAD))
                .collect::<std::result::Result<_, _>>()?,
            None => Vec::new(),
        };
        Ok(Self { id, addrs, secret })
    }
}

/// The secret of an invite that is being shown.
pub struct OpenInvite(Mutex<Option<([u8; 16], Instant)>>);

impl OpenInvite {
    /// Checks a proof, and uses the secret up if it is right.
    fn redeem(&self, proof: &[u8], session: &Session) -> bool {
        let Ok(mut slot) = self.0.lock() else {
            return false;
        };
        let Some((secret, created)) = *slot else {
            return false;
        };
        if created.elapsed() > INVITE_LIFETIME {
            *slot = None;
            return false;
        }
        let Ok(proof) = <[u8; 32]>::try_from(proof) else {
            return false;
        };
        // `blake3::Hash` compares in constant time.
        let valid = session.proof(&secret) == blake3::Hash::from_bytes(proof);
        if valid {
            *slot = None;
        }
        valid
    }
}

/// Values that bind pairing to this connection and these two devices.
struct Session {
    initiator: EndpointId,
    responder: EndpointId,
    exported: [u8; 32],
}

impl Session {
    fn new(conn: &Connection, initiator: EndpointId, responder: EndpointId) -> Result<Self> {
        let mut exported = [0; 32];
        conn.export_keying_material(&mut exported, b"sharelink pairing v1", b"")
            .map_err(|_| Error::Connection("no key material".into()))?;
        Ok(Self {
            initiator,
            responder,
            exported,
        })
    }

    fn hasher(&self, context: &str) -> blake3::Hasher {
        let mut hasher = blake3::Hasher::new_derive_key(context);
        hasher.update(self.initiator.as_bytes());
        hasher.update(self.responder.as_bytes());
        hasher.update(&self.exported);
        hasher
    }

    /// Proof of knowing the secret. Useless on any other connection.
    fn proof(&self, secret: &[u8; 16]) -> blake3::Hash {
        self.hasher("sharelink 2026-12-20 pairing link proof v1")
            .update(secret)
            .finalize()
    }

    fn commitment(&self, nonce: &[u8; 32]) -> blake3::Hash {
        self.hasher("sharelink 2026-12-20 pairing commitment v1")
            .update(nonce)
            .finalize()
    }

    /// Both devices get the same key, which nobody else can compute. An
    /// attacker between them would have two sessions with different keys.
    fn discovery_key(&self) -> DiscoveryKey {
        let hash = self
            .hasher("sharelink 2026-12-21 discovery key v1")
            .finalize();
        DiscoveryKey::from_bytes(*hash.as_bytes())
    }

    /// The 6 digits both screens show. An attacker between the devices has two
    /// different sessions, and has to fix their own nonces before seeing the
    /// others, so the codes match with a chance of only 1 in a million.
    fn code(&self, initiator_nonce: &[u8; 32], responder_nonce: &[u8; 32]) -> String {
        let hash = self
            .hasher("sharelink 2026-12-20 pairing code v1")
            .update(initiator_nonce)
            .update(responder_nonce)
            .finalize();
        let mut first = [0; 8];
        first.copy_from_slice(&hash.as_bytes()[..8]);
        let number = u64::from_le_bytes(first) % 1_000_000;
        format!("{:03} {:03}", number / 1000, number % 1000)
    }
}

struct Channel {
    tx: SendStream,
    rx: RecvStream,
    /// Sent with every message.
    name: String,
}

impl Channel {
    async fn send(&mut self, kind: fn(PairValue) -> PairBody, value: &[u8]) -> Result<()> {
        let body = kind(PairValue {
            name: self.name.clone(),
            value: value.to_vec(),
        });
        let bytes = encode_pairing(body)?;
        self.tx.write_all(&bytes).await.map_err(Error::connection)
    }

    async fn next(&mut self) -> Result<PairBody> {
        match decode_pairing(&read_frame(&mut self.rx).await?)? {
            PairBody::Abort(_) => Err(Error::Rejected("pairing was declined".into())),
            body => Ok(body),
        }
    }
}

/// Pairs with the device that showed a link or QR code. It gets our real name
/// at once, since the user chose it, and its user has to recognise us.
pub async fn pair_by_link(
    conn: &Connection,
    me: EndpointId,
    my_name: &str,
    invite: &Invite,
) -> Result<PairedDevice> {
    limited(conn, async {
        // The handshake proved this ID, which came from the link.
        if conn.remote_id() != invite.id {
            return Err(Error::Protocol("connected to another device"));
        }
        let mut channel = open(conn, my_name).await?;
        let session = Session::new(conn, me, invite.id)?;
        let proof = session.proof(&invite.secret);
        channel.send(PairBody::Link, proof.as_bytes()).await?;
        let PairBody::Confirm(answer) = channel.next().await? else {
            return Err(Error::Protocol("expected a confirmation"));
        };
        let device = device(conn, &answer.name, &session);
        finish(conn, &mut channel, true, device).await
    })
    .await
}

/// Pairs with a nearby device. Both users compare the code on their screens.
pub async fn pair_by_code<F, Fut>(
    conn: &Connection,
    me: EndpointId,
    names: Names<'_>,
    confirm: F,
) -> Result<PairedDevice>
where
    F: FnOnce(PairRequest) -> Fut,
    Fut: Future<Output = bool>,
{
    limited(conn, async {
        let mut channel = open(conn, names.shown).await?;
        let session = Session::new(conn, me, conn.remote_id())?;
        let mine = random()?;
        let commitment = session.commitment(&mine);
        channel
            .send(PairBody::Commit, commitment.as_bytes())
            .await?;
        let PairBody::Nonce(answer) = channel.next().await? else {
            return Err(Error::Protocol("expected a nonce"));
        };
        let theirs = nonce(&answer.value)?;
        channel.send(PairBody::Reveal, &mine).await?;
        let request = PairRequest {
            device: device(conn, &answer.name, &session),
            code: Some(session.code(&mine, &theirs)),
        };
        compare(conn, &mut channel, true, request, names.real, confirm).await
    })
    .await
}

/// Answers a pairing request of either kind.
pub async fn answer_pairing<F, Fut>(
    conn: &Connection,
    me: EndpointId,
    names: Names<'_>,
    invite: Option<&OpenInvite>,
    confirm: F,
) -> Result<PairedDevice>
where
    F: FnOnce(PairRequest) -> Fut,
    Fut: Future<Output = bool>,
{
    limited(conn, async {
        let (tx, rx) = conn.accept_bi().await.map_err(Error::connection)?;
        let name = names.shown.into();
        let mut channel = Channel { tx, rx, name };
        let session = Session::new(conn, conn.remote_id(), me)?;
        match channel.next().await? {
            PairBody::Link(proof) => {
                if !invite.is_some_and(|i| i.redeem(&proof.value, &session)) {
                    return Err(Error::Protocol("wrong, used or expired pairing link"));
                }
                let device = device(conn, &proof.name, &session);
                let request = PairRequest {
                    device: device.clone(),
                    code: None,
                };
                if !confirm(request).await {
                    return decline(conn, &mut channel).await;
                }
                channel.name = names.real.into();
                channel.send(PairBody::Confirm, &[]).await?;
                expect_confirm(&mut channel).await?;
                finish(conn, &mut channel, false, device).await
            }
            PairBody::Commit(commitment) => {
                let mine = random()?;
                channel.send(PairBody::Nonce, &mine).await?;
                let PairBody::Reveal(reveal) = channel.next().await? else {
                    return Err(Error::Protocol("expected a nonce"));
                };
                let theirs = nonce(&reveal.value)?;
                if session.commitment(&theirs).as_bytes()[..] != commitment.value[..] {
                    return Err(Error::Protocol("the nonce was changed"));
                }
                let request = PairRequest {
                    device: device(conn, &commitment.name, &session),
                    code: Some(session.code(&theirs, &mine)),
                };
                compare(conn, &mut channel, false, request, names.real, confirm).await
            }
            _ => Err(Error::Protocol("unexpected pairing message")),
        }
    })
    .await
}

/// Asks this user, then waits for the other. Both must agree, and only then do
/// they tell each other their real names.
async fn compare<F, Fut>(
    conn: &Connection,
    channel: &mut Channel,
    initiator: bool,
    request: PairRequest,
    real_name: &str,
    confirm: F,
) -> Result<PairedDevice>
where
    F: FnOnce(PairRequest) -> Fut,
    Fut: Future<Output = bool>,
{
    let mut device = request.device.clone();
    if !confirm(request).await {
        return decline(conn, channel).await;
    }
    if initiator {
        channel.send(PairBody::Confirm, &[]).await?;
        device.name = expect_confirm(channel).await?;
        // Goes out with the last confirmation, in `finish`.
        channel.name = real_name.into();
    } else {
        expect_confirm(channel).await?;
        channel.name = real_name.into();
        channel.send(PairBody::Confirm, &[]).await?;
        device.name = expect_confirm(channel).await?;
    }
    finish(conn, channel, initiator, device).await
}

/// Returns the name that came with it.
async fn expect_confirm(channel: &mut Channel) -> Result<String> {
    match channel.next().await? {
        PairBody::Confirm(value) => Ok(clean_name(&value.name)),
        _ => Err(Error::Protocol("expected a confirmation")),
    }
}

/// The initiator has the last word, and the responder waits for it, so that no
/// message is lost when the connection closes.
async fn finish(
    conn: &Connection,
    channel: &mut Channel,
    initiator: bool,
    device: PairedDevice,
) -> Result<PairedDevice> {
    if initiator {
        channel.send(PairBody::Confirm, &[]).await?;
        channel.tx.finish().map_err(Error::connection)?;
        // Resolves once the other side has received everything.
        let _ = channel.tx.stopped().await;
        conn.close(0u32.into(), b"paired");
    } else {
        channel.tx.finish().map_err(Error::connection)?;
        conn.closed().await;
    }
    Ok(device)
}

async fn decline(conn: &Connection, channel: &mut Channel) -> Result<PairedDevice> {
    channel.send(PairBody::Abort, &[]).await?;
    channel.tx.finish().map_err(Error::connection)?;
    let _ = tokio::time::timeout(Duration::from_secs(2), channel.tx.stopped()).await;
    conn.close(0u32.into(), b"declined");
    Err(Error::Rejected("pairing was declined".into()))
}

async fn open(conn: &Connection, my_name: &str) -> Result<Channel> {
    let (tx, rx) = conn.open_bi().await.map_err(Error::connection)?;
    let name = my_name.into();
    Ok(Channel { tx, rx, name })
}

async fn limited<T>(conn: &Connection, work: impl Future<Output = Result<T>>) -> Result<T> {
    let result = match tokio::time::timeout(TIME_LIMIT, work).await {
        Ok(result) => result,
        Err(_) => Err(Error::Connection("pairing took too long".into())),
    };
    if result.is_err() {
        conn.close(0u32.into(), b"pairing failed");
    }
    result
}

fn device(conn: &Connection, name: &str, session: &Session) -> PairedDevice {
    PairedDevice {
        id: conn.remote_id(),
        name: clean_name(name),
        key: Some(session.discovery_key()),
    }
}

/// A peer chooses its own name, so it must be safe to show and store.
pub(crate) fn clean_name(name: &str) -> String {
    // Also removes invisible characters that change text direction.
    let hidden = |c: char| matches!(c, '\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2060}'..='\u{206f}' | '\u{feff}');
    let name: String = name
        .chars()
        .filter(|c| !c.is_control() && !hidden(*c))
        .take(MAX_NAME)
        .collect();
    match name.trim() {
        "" => "unnamed device".into(),
        name => name.into(),
    }
}

fn nonce(value: &[u8]) -> Result<[u8; 32]> {
    value
        .try_into()
        .map_err(|_| Error::Protocol("nonce length"))
}

pub(crate) fn random<const N: usize>() -> Result<[u8; N]> {
    let mut out = [0; N];
    getrandom::fill(&mut out).map_err(|e| Error::from(std::io::Error::other(e.to_string())))?;
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn links_round_trip() {
        let id = iroh::SecretKey::generate().public();
        for addrs in [vec![], vec!["192.168.1.2:5000", "[fe80::1]:6000"]] {
            let addrs: Vec<SocketAddr> = addrs.iter().map(|a| a.parse().unwrap()).collect();
            let invite = Invite::new(id, addrs.clone()).unwrap();
            let parsed: Invite = invite.to_string().parse().unwrap();
            assert!(parsed.id == id && parsed.addrs == addrs && parsed.secret == invite.secret);
        }
    }

    #[test]
    fn bad_links_are_refused() {
        let id = iroh::SecretKey::generate().public();
        let good = Invite::new(id, vec![]).unwrap().to_string();
        let long = format!("{good}0");
        let bad_addr = format!("{good}/nowhere");
        let not_ascii = format!("{LINK_PREFIX}{id}/{}", "é".repeat(16));
        for bad in [
            "",
            "http://x",
            LINK_PREFIX,
            &good[..good.len() - 1],
            &long,
            &bad_addr,
            &not_ascii,
        ] {
            assert!(bad.parse::<Invite>().is_err(), "{bad}");
        }
    }

    #[test]
    fn damaged_links_never_crash() {
        let id = iroh::SecretKey::generate().public();
        let addrs = vec!["192.168.1.2:5000".parse().unwrap()];
        let good = Invite::new(id, addrs).unwrap().to_string();
        let good: Vec<char> = good.chars().collect();
        let odd = ['/', ',', ':', '[', '0', 'g', ' ', '\0', 'é', '\u{1f600}'];
        for at in 0..good.len() {
            let _ = good[..at].iter().collect::<String>().parse::<Invite>();
            for c in odd {
                let mut link = good.clone();
                link[at] = c;
                let _ = link.iter().collect::<String>().parse::<Invite>();
                link.insert(at, c);
                let _ = link.iter().collect::<String>().parse::<Invite>();
            }
        }
    }

    #[test]
    fn names_are_cleaned() {
        assert_eq!(clean_name("My\x1b[31m phone\n"), "My[31m phone");
        assert_eq!(clean_name("a\u{202e}b"), "ab");
        assert_eq!(clean_name(" \t"), "unnamed device");
        assert_eq!(clean_name(&"x".repeat(500)).len(), MAX_NAME);
    }
}
