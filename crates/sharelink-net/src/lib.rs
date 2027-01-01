//! Connections and transfers. The only crate that uses iroh.

mod about;
mod control;
mod discovery;
mod limit;
mod link;
mod pace;
mod pair;
#[cfg(test)]
mod pause_test;
mod receive;
mod send;
mod version;

pub use about::{About, Platform, clean_name};
pub use discovery::{Diagnostics, DiscoveryKey, NetworkInterface};
pub use iroh::endpoint::Connection;
/// The encryption that connections use, for other connections too. It includes
/// a key exchange that is safe from quantum computers.
pub use iroh::tls::default_provider as encryption;
pub use iroh::{EndpointId, SecretKey};
pub use limit::Limit;
pub use link::{Link, Medium, gateways, watch_link};
pub use pair::{
    Invite, Names, OpenInvite, PairRequest, PairedDevice, answer_pairing, pair_by_code,
    pair_by_link, temporary_name,
};
pub use receive::{IncomingOffer, receive, receive_or_pause, wait_for_sender};
pub use send::{NetworkReport, SourceFile, send, send_or_pause, transfer_id};
pub use version::{VERSION, VERSION_TEXT};

use discovery::Discovery;
use iroh::endpoint::{BindOpts, ConnectionError, QuicTransportConfig, presets};
use iroh::{Endpoint, EndpointAddr, RelayMode, TransportAddr};
use sharelink_proto::{ALPN_PAIR, ALPN_TRANSFER, Body, Continue, FormatError, Removed};
use std::fmt::Display;
use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

/// The UDP port of a device that can be reached by address. Not one that systems
/// give to programs at random, and not in use by a known one.
pub const LAN_PORT: u16 = 29417;

/// Chunks read, sent or received at the same time.
const IN_FLIGHT: usize = 8;

const TELL_TIMEOUT: Duration = Duration::from_secs(5);

/// Long enough for a phone whose Wi-Fi sleeps between packets.
const PROBE_TIMEOUT: Duration = Duration::from_secs(3);

/// Codes given when closing a connection on purpose.
const CLOSE_FAILED: u64 = 1;
const CLOSE_NOT_PAIRED: u64 = 2;
const CLOSE_REPLACED: u64 = 3;
const CLOSE_CANCELLED: u64 = 4;
const CLOSE_PAUSED: u64 = 5;
/// Answers to `Continue`.
const CLOSE_CONTINUES: u64 = 6;
const CLOSE_PAUSED_HERE: u64 = 7;
const CLOSE_GONE: u64 = 8;

#[derive(Debug)]
pub enum Error {
    Transfer(sharelink_transfer::Error),
    Format(FormatError),
    /// The connection could not be made, or was lost. Sending again resumes.
    Connection(String),
    /// The receiver said no.
    Rejected(String),
    /// The other device has removed this one.
    Removed,
    /// Someone cancelled on the other device.
    Cancelled,
    /// Paused, here or on the other device. What arrived is kept, and
    /// sending again continues.
    Paused,
    /// Not a transfer: the other device asks for one with this ID that this one
    /// was sending to it. Answer with `answer_asked`.
    Asked([u8; 16]),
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
            Self::Removed => write!(f, "the other device removed this one. Pair them again"),
            Self::Cancelled => write!(f, "cancelled on the other device"),
            Self::Paused => write!(f, "paused"),
            Self::Asked(_) => write!(f, "the other device asked to continue a transfer"),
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

/// iroh's own settings, except for how a sender reacts to lost packets.
pub fn transport_config() -> QuicTransportConfig {
    QuicTransportConfig::builder()
        .congestion_controller_factory(Arc::new(pace::LocalNetwork))
        .build()
}

/// This device on the network.
#[derive(Clone)]
pub struct Node {
    id: EndpointId,
    /// None once closed. Its ports stay in use as long as any copy of it
    /// exists, and copies of a node can outlive it.
    endpoint: Arc<Mutex<Option<Endpoint>>>,
    discovery: Option<Discovery>,
    name: Arc<Mutex<String>>,
}

impl Node {
    /// Starts listening. Uses no relay, no lookup server and no port mapping,
    /// so nothing outside the local network is contacted.
    pub async fn start(key: SecretKey, mdns: bool) -> Result<Self> {
        Self::start_on(key, mdns, 0).await
    }

    /// Like `start`, on a fixed UDP port. Fails if the port is in use. 0 means
    /// any free port.
    pub async fn start_on(key: SecretKey, mdns: bool, port: u16) -> Result<Self> {
        let mut endpoint = Endpoint::builder(presets::Minimal)
            .secret_key(key)
            .relay_mode(RelayMode::Disabled)
            .transport_config(transport_config())
            .alpns(vec![ALPN_TRANSFER.to_vec()]);
        if port != 0 {
            // As without a port, IPv6 may be missing.
            let optional = BindOpts::default().set_is_required(false);
            endpoint = endpoint
                .clear_ip_transports()
                .bind_addr((Ipv4Addr::UNSPECIFIED, port))
                .map_err(Error::connection)?
                .bind_addr_with_opts((Ipv6Addr::UNSPECIFIED, port), optional)
                .map_err(Error::connection)?;
        }
        let endpoint = endpoint.bind().await.map_err(Error::connection)?;
        // Without a network there is nothing to find, which is no reason to fail.
        let discovery = mdns
            .then(|| Discovery::start(endpoint.id(), endpoint.bound_sockets()))
            .and_then(Result::ok);
        if let Some(discovery) = &discovery {
            let lookup = endpoint.address_lookup().map_err(Error::connection)?;
            lookup.add(discovery.lookup());
        }
        Ok(Self {
            id: endpoint.id(),
            endpoint: Arc::new(Mutex::new(Some(endpoint))),
            discovery,
            name: Arc::default(),
        })
    }

    fn endpoint(&self) -> Option<Endpoint> {
        let endpoint = self.endpoint.lock().unwrap_or_else(PoisonError::into_inner);
        endpoint.clone()
    }

    /// Sets the name that paired devices are told with every transfer. Until
    /// then, they are told none, and keep the one they know.
    pub fn set_name(&self, name: &str) {
        *self.name.lock().unwrap_or_else(PoisonError::into_inner) = name.into();
    }

    fn name(&self) -> String {
        let name = self.name.lock().unwrap_or_else(PoisonError::into_inner);
        name.clone()
    }

    /// Sets the paired devices, which can then find this one and be found.
    /// Call it again after every change.
    pub fn set_paired(&self, devices: &[PairedDevice]) {
        if let Some(discovery) = &self.discovery {
            discovery.set_paired(devices);
        }
    }

    /// Shows this device to others nearby as ready to pair, or hides it again.
    /// Everyone on the network can see its ID and this name meanwhile, so use a
    /// temporary one.
    pub fn announce(&self, name: Option<&str>) {
        if let Some(discovery) = &self.discovery {
            discovery.show(name);
        }
    }

    /// Looks for other devices, and shows this one to them, at once instead of
    /// at the next regular time.
    pub fn refresh(&self) {
        if let Some(discovery) = &self.discovery {
            discovery.refresh();
        }
    }

    /// What the search for devices does at the moment.
    pub async fn diagnostics(&self) -> Diagnostics {
        match &self.discovery {
            Some(discovery) => discovery.diagnostics().await,
            None => Diagnostics {
                problem: Some("discovery could not start".into()),
                ..Diagnostics::default()
            },
        }
    }

    /// Reports the nearby devices that are ready to pair, on every change.
    pub async fn watch_nearby(&self, on_change: impl FnMut(Vec<PairedDevice>)) {
        if let Some(discovery) = &self.discovery {
            discovery.watch_nearby(on_change).await;
        }
    }

    /// Reports which paired devices are on this network, and what leads to
    /// them, on every change.
    pub async fn watch_reachable(&self, on_change: impl FnMut(Vec<(EndpointId, Medium)>)) {
        if let Some(discovery) = &self.discovery {
            discovery.watch_reachable(on_change).await;
        }
    }

    /// Waits until a paired device appears on the network, or gets a new
    /// address. Without discovery, this never ends.
    pub async fn wait_for(&self, peer: EndpointId) {
        match &self.discovery {
            Some(discovery) => discovery.wait_for(peer).await,
            None => std::future::pending().await,
        }
    }

    pub fn id(&self) -> EndpointId {
        self.id
    }

    /// Local addresses this device listens on. None once this node is closed.
    pub fn sockets(&self) -> Vec<SocketAddr> {
        self.endpoint()
            .map(|e| e.bound_sockets())
            .unwrap_or_default()
    }

    /// Addresses other devices on the local network can use.
    pub fn addresses(&self) -> Vec<SocketAddr> {
        let addr = self.endpoint().map(|e| e.addr());
        addr.iter().flat_map(|a| a.ip_addrs()).copied().collect()
    }

    /// Allows or refuses pairing requests. Refused until this is called.
    pub fn allow_pairing(&self, allow: bool) {
        let mut alpns = vec![ALPN_TRANSFER.to_vec()];
        if allow {
            alpns.push(ALPN_PAIR.to_vec());
        }
        if let Some(endpoint) = self.endpoint() {
            endpoint.set_alpns(alpns);
        }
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
        let endpoint = self
            .endpoint()
            .ok_or_else(|| Error::connection("Sharelink has stopped here"))?;
        endpoint
            .connect(target, alpn)
            .await
            .map_err(Error::connection)
    }

    /// Waits for a connection attempt. Returns `None` once this node is closed.
    pub async fn accept(&self) -> Option<Attempt> {
        Some(Attempt(self.endpoint()?.accept().await?))
    }

    pub fn is_closed(&self) -> bool {
        self.endpoint().is_none_or(|e| e.is_closed())
    }

    /// Closes all connections. Transfers in progress save their state. The
    /// ports are free again soon afterwards.
    pub async fn close(&self) {
        if let Some(discovery) = &self.discovery {
            discovery.stop();
        }
        if let Some(endpoint) = self.endpoint() {
            endpoint.close().await;
        }
        *self.endpoint.lock().unwrap_or_else(PoisonError::into_inner) = None;
    }
}

/// Whether this very device answers at an address, which can belong to another
/// one by now. Check a doubtful address with this before giving it to `connect`:
/// if another device answers there first, the attempt fails, even if there are
/// better addresses. iroh 1.7.0 also remembers the address, so later attempts
/// can fail too.
///
/// This uses a key and a port of its own, both only once. The other device sees
/// a stranger, and refuses it.
pub async fn answers_at(peer: EndpointId, addr: SocketAddr) -> bool {
    let Ok(node) = Node::start(SecretKey::generate(), false).await else {
        return false;
    };
    let answer = tokio::time::timeout(PROBE_TIMEOUT, node.connect(peer, &[addr])).await;
    node.close().await;
    matches!(answer, Ok(Ok(_)))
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

/// Turns away a device that is not paired, before reading anything from it. It
/// then knows that it was removed, so this must not be used for other reasons.
pub fn refuse_unpaired(conn: &Connection) {
    conn.close((CLOSE_NOT_PAIRED as u32).into(), b"not paired");
}

/// Tells a device that it was removed here, over a connection to it. Returns
/// once it has closed the connection, or after a few seconds.
pub async fn tell_removed(conn: &Connection) -> Result<()> {
    let (tx, rx) = conn.open_bi().await.map_err(Error::connection)?;
    let mut control = control::Control { tx, rx };
    control.send(Body::Removed(Removed {})).await?;
    // Closing at once could overtake the message.
    let _ = tokio::time::timeout(TELL_TIMEOUT, conn.closed()).await;
    refuse_unpaired(conn);
    Ok(())
}

/// What a sender says when the receiver asks it to continue a transfer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Continues {
    /// It connects by itself.
    Yes,
    /// Its user paused it.
    PausedThere,
    /// It was cancelled, has ended, or its files are gone.
    Gone,
}

/// Asks a sender, over a connection to it, to continue a transfer. Only for a
/// device that said it understands this, see `IncomingOffer::can_continue`.
pub async fn ask_to_continue(conn: &Connection, transfer_id: [u8; 16]) -> Result<Continues> {
    let ask = async {
        let (tx, rx) = conn.open_bi().await.map_err(Error::connection)?;
        let mut control = control::Control { tx, rx };
        let transfer_id = transfer_id.to_vec();
        control
            .send(Body::Continue(Continue { transfer_id }))
            .await?;
        // It answers by closing, so that no answer can be overtaken by that.
        let _ = tokio::time::timeout(TELL_TIMEOUT, conn.closed()).await;
        Ok(())
    };
    // A refusal can come before the question is out, and counts all the same.
    let asked: Result<()> = ask.await;
    for (code, answer) in [
        (CLOSE_CONTINUES, Continues::Yes),
        (CLOSE_PAUSED_HERE, Continues::PausedThere),
        (CLOSE_GONE, Continues::Gone),
    ] {
        if closed_with(conn, code) {
            return Ok(answer);
        }
    }
    if closed_with(conn, CLOSE_NOT_PAIRED) {
        return Err(Error::Removed);
    }
    asked?;
    Err(Error::Connection("no answer".into()))
}

/// Answers `Error::Asked`.
pub fn answer_asked(conn: &Connection, answer: Continues) {
    let code = match answer {
        Continues::Yes => CLOSE_CONTINUES,
        Continues::PausedThere => CLOSE_PAUSED_HERE,
        Continues::Gone => CLOSE_GONE,
    };
    conn.close((code as u32).into(), b"");
}

/// Ends a transfer for good. The other device is told, and does not retry.
pub fn cancel(conn: &Connection) {
    conn.close((CLOSE_CANCELLED as u32).into(), b"cancelled");
}

/// Stops a transfer for now. The other device is told, keeps what it has, and
/// does not retry. Sending again continues.
pub fn pause(conn: &Connection) {
    conn.close((CLOSE_PAUSED as u32).into(), b"paused");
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
