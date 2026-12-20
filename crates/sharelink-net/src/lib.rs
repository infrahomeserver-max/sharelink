//! Connections and transfers. The only crate that uses iroh.

mod control;
mod pair;
mod receive;
mod send;

pub use iroh::endpoint::Connection;
pub use iroh::{EndpointId, SecretKey};
pub use pair::{Invite, PairRequest, PairedDevice, answer_pairing, pair_by_code, pair_by_link};
pub use receive::{IncomingOffer, receive};
pub use send::{SourceFile, send};

use iroh::endpoint::presets;
use iroh::{Endpoint, EndpointAddr, RelayMode};
use iroh_mdns_address_lookup::MdnsAddressLookup;
use sharelink_proto::{ALPN_PAIR, ALPN_TRANSFER, FormatError};
use std::fmt::Display;
use std::net::SocketAddr;
use std::sync::Arc;

/// Chunks read, sent or received at the same time.
const IN_FLIGHT: usize = 8;

/// Codes given when closing a connection on purpose.
const CLOSE_FAILED: u64 = 1;
const CLOSE_NOT_PAIRED: u64 = 2;
const CLOSE_REPLACED: u64 = 3;

#[derive(Debug)]
pub enum Error {
    Transfer(sharelink_transfer::Error),
    Format(FormatError),
    /// The connection could not be made, or was lost. Sending again resumes.
    Connection(String),
    /// The receiver said no.
    Rejected(String),
    /// The other device reported a problem.
    Peer(String),
    /// The other device broke the protocol.
    Protocol(&'static str),
    /// The file was modified while it was being sent.
    SourceChanged(String),
}

pub type Result<T> = std::result::Result<T, Error>;

impl Error {
    fn connection(e: impl Display) -> Self {
        Self::Connection(e.to_string())
    }
}

impl Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Transfer(e) => e.fmt(f),
            Self::Format(e) => e.fmt(f),
            Self::Connection(e) => write!(f, "connection failed: {e}"),
            Self::Rejected(why) => write!(f, "the receiver declined: {}", why.escape_debug()),
            Self::Peer(why) => write!(f, "the other device reported: {}", why.escape_debug()),
            Self::Protocol(what) => write!(f, "the other device broke the protocol: {what}"),
            Self::SourceChanged(name) => write!(f, "{name} changed while it was being sent"),
        }
    }
}

impl std::error::Error for Error {}

impl From<sharelink_transfer::Error> for Error {
    fn from(e: sharelink_transfer::Error) -> Self {
        Self::Transfer(e)
    }
}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        Self::Transfer(e.into())
    }
}

impl From<FormatError> for Error {
    fn from(e: FormatError) -> Self {
        Self::Format(e)
    }
}

#[derive(Debug, Clone, Copy)]
pub struct Progress {
    pub file_index: u32,
    pub file_done: u64,
    pub file_size: u64,
}

pub type OnProgress = Arc<dyn Fn(Progress) + Send + Sync>;

/// This device on the network.
#[derive(Debug, Clone)]
pub struct Node {
    endpoint: Endpoint,
}

impl Node {
    /// Starts listening. Uses no relay, no lookup server and no port mapping,
    /// so nothing outside the local network is contacted.
    pub async fn start(key: SecretKey, mdns: bool) -> Result<Self> {
        let mut builder = Endpoint::builder(presets::Minimal)
            .secret_key(key)
            .relay_mode(RelayMode::Disabled)
            .alpns(vec![ALPN_TRANSFER.to_vec()]);
        if mdns {
            builder =
                builder.address_lookup(MdnsAddressLookup::builder().service_name("sharelink"));
        }
        let endpoint = builder.bind().await.map_err(Error::connection)?;
        Ok(Self { endpoint })
    }

    pub fn id(&self) -> EndpointId {
        self.endpoint.id()
    }

    /// Local addresses this device listens on.
    pub fn sockets(&self) -> Vec<SocketAddr> {
        self.endpoint.bound_sockets()
    }

    /// Addresses other devices on the local network can use.
    pub fn addresses(&self) -> Vec<SocketAddr> {
        self.endpoint.addr().ip_addrs().copied().collect()
    }

    /// Allows or refuses pairing requests. Refused until this is called.
    pub fn allow_pairing(&self, allow: bool) {
        let mut alpns = vec![ALPN_TRANSFER.to_vec()];
        if allow {
            alpns.push(ALPN_PAIR.to_vec());
        }
        self.endpoint.set_alpns(alpns);
    }

    /// Connects to a device to send files. Its key is checked during the
    /// handshake. The device is also looked up on the local network.
    pub async fn connect(&self, peer: EndpointId, addrs: &[SocketAddr]) -> Result<Connection> {
        self.dial(peer, addrs, ALPN_TRANSFER).await
    }

    /// Connects to a device to pair with it.
    pub async fn connect_to_pair(
        &self,
        peer: EndpointId,
        addrs: &[SocketAddr],
    ) -> Result<Connection> {
        self.dial(peer, addrs, ALPN_PAIR).await
    }

    async fn dial(
        &self,
        peer: EndpointId,
        addrs: &[SocketAddr],
        alpn: &[u8],
    ) -> Result<Connection> {
        let target = addrs
            .iter()
            .fold(EndpointAddr::new(peer), |t, addr| t.with_ip_addr(*addr));
        self.endpoint
            .connect(target, alpn)
            .await
            .map_err(Error::connection)
    }

    /// Waits for a connection attempt. Returns `None` once this node is closed.
    pub async fn accept(&self) -> Option<Attempt> {
        Some(Attempt(self.endpoint.accept().await?))
    }

    pub fn is_closed(&self) -> bool {
        self.endpoint.is_closed()
    }

    /// Closes all connections. Transfers in progress save their state.
    pub async fn close(&self) {
        self.endpoint.close().await;
    }
}

/// A connection attempt. Finish it in its own task, so that a slow or hostile
/// device does not hold up others.
pub struct Attempt(iroh::endpoint::Incoming);

pub enum Inbound {
    Transfer(Connection),
    Pairing(Connection),
}

impl Attempt {
    pub async fn finish(self) -> Result<Inbound> {
        let conn = self.0.await.map_err(Error::connection)?;
        match conn.alpn() {
            ALPN_PAIR => Ok(Inbound::Pairing(conn)),
            _ => Ok(Inbound::Transfer(conn)),
        }
    }
}

/// Turns away a device that is not paired, before reading anything from it.
pub fn refuse_unpaired(conn: &Connection) {
    conn.close((CLOSE_NOT_PAIRED as u32).into(), b"not paired");
}
