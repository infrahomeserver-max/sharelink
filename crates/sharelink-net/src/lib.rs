//! Connections and transfers. The only crate that uses iroh.

mod control;
mod pair;
mod receive;
mod send;

pub use iroh::endpoint::Connection;
pub use iroh::{EndpointId, SecretKey};
pub use pair::{
    Invite, OpenInvite, PairRequest, PairedDevice, answer_pairing, pair_by_code, pair_by_link,
};
pub use receive::{IncomingOffer, receive};
pub use send::{SourceFile, send};

use iroh::endpoint::{ConnectionError, presets};
use iroh::endpoint_info::UserData;
use iroh::{Endpoint, EndpointAddr, RelayMode, TransportAddr};
use iroh_mdns_address_lookup::{DiscoveryEvent, MdnsAddressLookup};
use n0_future::StreamExt;
use sharelink_proto::{ALPN_PAIR, ALPN_TRANSFER, FormatError};
use std::collections::BTreeMap;
use std::fmt::Display;
use std::net::SocketAddr;
use std::sync::Arc;

/// Marks a device that is ready to pair. The rest is its name.
const PAIR_PREFIX: &str = "pair:";

/// Chunks read, sent or received at the same time.
const IN_FLIGHT: usize = 8;

/// Codes given when closing a connection on purpose.
const CLOSE_FAILED: u64 = 1;
const CLOSE_NOT_PAIRED: u64 = 2;
const CLOSE_REPLACED: u64 = 3;
const CLOSE_CANCELLED: u64 = 4;

#[derive(Debug)]
pub enum Error {
    Transfer(sharelink_transfer::Error),
    Format(FormatError),
    /// The connection could not be made, or was lost. Sending again resumes.
    Connection(String),
    /// The receiver said no.
    Rejected(String),
    /// Someone cancelled on the other device.
    Cancelled,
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
            Self::Cancelled => write!(f, "cancelled on the other device"),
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
    mdns: Option<MdnsAddressLookup>,
}

impl Node {
    /// Starts listening. Uses no relay, no lookup server and no port mapping,
    /// so nothing outside the local network is contacted.
    pub async fn start(key: SecretKey, mdns: bool) -> Result<Self> {
        let endpoint = Endpoint::builder(presets::Minimal)
            .secret_key(key)
            .relay_mode(RelayMode::Disabled)
            .alpns(vec![ALPN_TRANSFER.to_vec()])
            .bind()
            .await
            .map_err(Error::connection)?;
        // Without a network there is nothing to find, which is no reason to fail.
        let mdns = mdns
            .then(|| MdnsAddressLookup::builder().service_name("sharelink"))
            .and_then(|b| b.build(endpoint.id()).ok());
        if let Some(mdns) = &mdns {
            let lookup = endpoint.address_lookup().map_err(Error::connection)?;
            lookup.add(mdns.clone());
        }
        Ok(Self { endpoint, mdns })
    }

    /// Shows this device to others nearby as ready to pair, or hides it again.
    pub fn announce(&self, name: Option<&str>) {
        let data = name.map(|name| {
            let mut text = format!("{PAIR_PREFIX}{name}");
            while text.len() > UserData::MAX_LENGTH {
                text.pop();
            }
            text
        });
        let data = data.and_then(|text| UserData::try_from(text).ok());
        self.endpoint.set_user_data_for_address_lookup(data);
    }

    /// Reports the nearby devices that are ready to pair, on every change.
    pub async fn watch_nearby(&self, mut on_change: impl FnMut(Vec<PairedDevice>)) {
        let Some(mdns) = &self.mdns else { return };
        let mut events = mdns.subscribe().await;
        let mut found: BTreeMap<EndpointId, String> = BTreeMap::new();
        while let Some(event) = events.next().await {
            let before = found.clone();
            match event {
                DiscoveryEvent::Discovered { endpoint_info, .. } => {
                    let id = endpoint_info.endpoint_id;
                    let data = endpoint_info.data.user_data().map(|d| d.to_string());
                    match data.as_deref().and_then(|d| d.strip_prefix(PAIR_PREFIX)) {
                        // Limited, since anyone nearby can announce devices.
                        Some(name) if found.len() < 50 => {
                            found.insert(id, pair::clean_name(name));
                        }
                        Some(_) => {}
                        None => {
                            found.remove(&id);
                        }
                    }
                }
                DiscoveryEvent::Expired { endpoint_id } => {
                    found.remove(&endpoint_id);
                }
                _ => {}
            }
            if found != before {
                let list = found.iter().map(|(id, name)| PairedDevice {
                    id: *id,
                    name: name.clone(),
                });
                on_change(list.collect());
            }
        }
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

/// Ends a transfer for good. The other device is told, and does not retry.
pub fn cancel(conn: &Connection) {
    conn.close((CLOSE_CANCELLED as u32).into(), b"cancelled");
}

/// The addresses the other device is using.
pub fn peer_addresses(conn: &Connection) -> Vec<SocketAddr> {
    let paths = conn.paths();
    let addrs = paths.iter().filter_map(|path| match path.remote_addr() {
        TransportAddr::Ip(addr) => Some(*addr),
        _ => None,
    });
    addrs.collect()
}

/// Whether the other device closed the connection with this code.
fn closed_with(conn: &Connection, code: u64) -> bool {
    matches!(conn.close_reason(), Some(ConnectionError::ApplicationClosed(close))
        if u64::from(close.error_code) == code)
}
