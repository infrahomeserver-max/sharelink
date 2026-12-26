//! Finds devices on the local network without telling strangers who is there.
//! See `docs/SPEC.md`, section 6.1.
//!
//! A record holds one tag for each paired device. A tag is a keyed hash that
//! only that device can compute, and it changes every 15 minutes. Names in the
//! record are random. Only while the user is pairing does it also hold the
//! device ID and a name. Everything received here is untrusted: a copied or
//! invented record at most leads to a connection that fails the key check.

use crate::link::NetworkCache;
use crate::pair::{clean_name, random};
use crate::{EndpointId, Error, Medium, PairedDevice, Result};
use iroh::address_lookup::{self, AddressLookup, Item};
use iroh::endpoint_info::EndpointInfo;
use mdns_sd::{
    DaemonEvent, DaemonStatus, EnabledIntf, Membership, Receiver, ResolvedService, ScopedIp,
    ServiceDaemon, ServiceEvent, ServiceInfo,
};
use n0_future::boxed::BoxStream;
use n0_future::stream;
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::fmt;
use std::net::{IpAddr, SocketAddr};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::sync::{Notify, watch};
use tokio::task::AbortHandle;
use tokio::time::Instant;

const SERVICE: &str = "_sharelink._udp.local.";
const VERSION: &str = "1";
const WINDOW_SECS: u64 = 900;
/// Short, so that records of devices that left are soon forgotten.
const TTL_SECS: u32 = 120;
/// How long a connection attempt waits for the device to be found.
const LOOKUP_TIME: Duration = Duration::from_secs(10);
const RECHECK_TIME: Duration = Duration::from_secs(5);
/// How long a known device has to answer when the user looks again. Asked
/// twice, and long enough for a phone that saves power.
const VERIFY_TIME: Duration = Duration::from_secs(10);
/// Records are filled up to a multiple of this with random tags, which hides
/// how many devices are paired.
const TAGS_PER_ENTRY: usize = 7;
const MAX_ENTRIES: usize = 16;
/// Limits what strangers can make us remember.
const MAX_RECORDS: usize = 256;
const MAX_ADDRS: usize = 16;
const MAX_NAME_LEN: usize = 200;
const OWN_NAMES: usize = 16;

type Tag = [u8; 16];

/// Lets two paired devices recognise each other. Never sent, and not shown in
/// debug output.
#[derive(Clone, PartialEq, Eq)]
pub struct DiscoveryKey([u8; 32]);

impl DiscoveryKey {
    pub fn from_bytes(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub fn to_bytes(&self) -> [u8; 32] {
        self.0
    }

    /// The tag `from` shows to the other device of this pair.
    fn tag(&self, from: EndpointId, window: u64) -> Tag {
        let mut hasher = blake3::Hasher::new_keyed(&self.0);
        hasher.update(b"sharelink discovery tag v1");
        hasher.update(from.as_bytes());
        hasher.update(&window.to_le_bytes());
        let mut tag = [0; 16];
        hasher.finalize_xof().fill(&mut tag);
        tag
    }
}

impl fmt::Debug for DiscoveryKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("DiscoveryKey(hidden)")
    }
}

/// What another device announced.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Record {
    tags: Vec<Tag>,
    pairing: Option<(EndpointId, String)>,
    addrs: BTreeSet<SocketAddr>,
}

/// What this device announces.
#[derive(Debug, Default)]
struct Announced {
    peers: Vec<(EndpointId, DiscoveryKey)>,
    /// Set while the user is pairing.
    name: Option<String>,
}

struct Shared {
    me: EndpointId,
    sockets: Vec<SocketAddr>,
    daemon: ServiceDaemon,
    announced: Mutex<Announced>,
    /// The record has to be built anew.
    changed: Notify,
    announce_again: Notify,
    ask_again: Notify,
    seen: watch::Sender<BTreeMap<String, Record>>,
    /// The names of this device's own latest records, which it hears too. An
    /// old one can still arrive after it was replaced.
    own: Mutex<VecDeque<String>>,
    last_record: Mutex<Option<SystemTime>>,
    last_announcement: Mutex<Option<SystemTime>>,
}

/// Announces this device and listens for others, until dropped.
#[derive(Clone)]
pub struct Discovery {
    shared: Arc<Shared>,
    _tasks: Arc<Tasks>,
}

struct Tasks(ServiceDaemon, [AbortHandle; 3]);

impl Drop for Tasks {
    fn drop(&mut self) {
        for task in &self.1 {
            task.abort();
        }
        let _ = self.0.shutdown();
    }
}

/// What discovery does at the moment, to find out why a device is not seen.
/// Only for the screen, since it has this device's addresses.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Diagnostics {
    /// Why nothing can be sent or received at all.
    pub problem: Option<String>,
    pub interfaces: Vec<NetworkInterface>,
    /// How many records of other devices are known, also of strangers. One that
    /// is not heard again is forgotten after 2 minutes.
    pub records: usize,
    /// When a new or changed record was last heard.
    pub last_record: Option<SystemTime>,
    /// When this device last announced itself without being asked.
    pub last_announcement: Option<SystemTime>,
}

/// A network interface that is used to find devices.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NetworkInterface {
    pub name: String,
    pub addresses: Vec<IpAddr>,
    /// Why this device cannot listen there.
    pub problem: Option<String>,
}

/// All interfaces but the one inside this computer, and the reason if there
/// are no sockets.
fn describe(status: DaemonStatus) -> (Vec<NetworkInterface>, Option<String>) {
    let DaemonStatus::Running(state) = status else {
        return (Vec::new(), Some("discovery has stopped".into()));
    };
    let interface = |intf: &EnabledIntf| {
        let sides: Vec<&Membership> = [intf.ipv4(), intf.ipv6()].into_iter().flatten().collect();
        let addresses = sides.iter().flat_map(|m| m.addrs()).copied().collect();
        let problem = sides.iter().find_map(|m| m.join_error());
        NetworkInterface {
            name: intf.name().into(),
            addresses,
            problem: problem.map(str::to_owned),
        }
    };
    let used = state.enabled_intfs().iter().map(interface);
    let used = used.filter(|i| !i.addresses.iter().all(IpAddr::is_loopback));
    // IPv6 is often turned off, and IPv4 is enough.
    let problem = state.ipv4_socket().bind_error().map(str::to_owned);
    (used.collect(), problem)
}

/// How often things happen again without a reason.
#[derive(Debug, Clone, Copy)]
struct Pace {
    /// Checked often, since timers stand still while a computer sleeps.
    check: Duration,
    /// Twice before others forget a record, in case one is lost.
    announce: Duration,
    /// `mdns-sd` waits twice as long after each question, up to an hour. From
    /// the start, that is about a minute between questions at most.
    ask: Duration,
}

impl Default for Pace {
    fn default() -> Self {
        Self {
            check: Duration::from_secs(10),
            announce: Duration::from_secs(45),
            ask: Duration::from_secs(120),
        }
    }
}

/// Uses the clock on the wall, which goes on during sleep. If it was set back,
/// too often is better than never.
fn due(last: SystemTime, now: SystemTime, every: Duration) -> bool {
    now.duration_since(last).is_ok_and(|t| t >= every) || now < last
}

impl Discovery {
    pub fn start(me: EndpointId, sockets: Vec<SocketAddr>) -> Result<Self> {
        let daemon = ServiceDaemon::new().map_err(Error::connection)?;
        Self::start_with(me, sockets, daemon, Pace::default())
    }

    /// Announces this device and asks for others at once. Known devices that do
    /// not answer are forgotten. For when the user asks, or when the app was
    /// not able to listen for a while.
    pub fn refresh(&self) {
        self.shared.announce_again.notify_one();
        self.shared.ask_again.notify_one();
        for name in self.shared.known() {
            // One that is not checked now is forgotten later on its own.
            let _ = self.shared.daemon.verify(name, VERIFY_TIME);
        }
    }

    fn start_with(
        me: EndpointId,
        sockets: Vec<SocketAddr>,
        daemon: ServiceDaemon,
        pace: Pace,
    ) -> Result<Self> {
        let news = daemon.monitor().map_err(Error::connection)?;
        let events = daemon.browse(SERVICE).map_err(Error::connection)?;
        let shared = Arc::new(Shared {
            me,
            sockets,
            daemon: daemon.clone(),
            announced: Mutex::default(),
            changed: Notify::new(),
            announce_again: Notify::new(),
            ask_again: Notify::new(),
            seen: watch::Sender::default(),
            own: Mutex::default(),
            last_record: Mutex::default(),
            last_announcement: Mutex::default(),
        });
        let listen = tokio::spawn(listen(shared.clone(), events, pace));
        let announce = tokio::spawn(announce(shared.clone(), pace));
        // The library tells when it has really announced something. It does
        // nothing without a network.
        let note = tokio::spawn({
            let shared = shared.clone();
            async move {
                while let Ok(event) = news.recv_async().await {
                    if let DaemonEvent::Announce(..) = event {
                        *lock(&shared.last_announcement) = Some(SystemTime::now());
                    }
                }
            }
        });
        let tasks = [&listen, &announce, &note].map(|task| task.abort_handle());
        Ok(Self {
            shared,
            _tasks: Arc::new(Tasks(daemon, tasks)),
        })
    }

    pub async fn diagnostics(&self) -> Diagnostics {
        let status = async {
            let status = self.shared.daemon.status().ok()?;
            status.recv_async().await.ok()
        };
        let status = tokio::time::timeout(Duration::from_secs(5), status).await;
        let status = status.ok().flatten().unwrap_or(DaemonStatus::Shutdown);
        let (interfaces, problem) = describe(status);
        Diagnostics {
            problem,
            interfaces,
            records: self.shared.seen.borrow().len(),
            last_record: *lock(&self.shared.last_record),
            last_announcement: *lock(&self.shared.last_announcement),
        }
    }

    pub fn lookup(&self) -> impl AddressLookup + use<> {
        Lookup(self.shared.clone())
    }

    /// The devices that may recognise this one, and that it can find.
    pub fn set_paired(&self, devices: &[PairedDevice]) {
        let peers = devices.iter().filter_map(|d| Some((d.id, d.key.clone()?)));
        lock(&self.shared.announced).peers = peers.collect();
        self.shared.changed.notify_one();
    }

    /// Shows this device to everyone nearby as ready to pair, or hides it.
    pub fn show(&self, name: Option<&str>) {
        lock(&self.shared.announced).name = name.map(str::to_owned);
        self.shared.changed.notify_one();
    }

    /// Reports the devices that are ready to pair, now and on every change.
    pub async fn watch_nearby(&self, mut on_change: impl FnMut(Vec<PairedDevice>)) {
        let mut seen = self.shared.seen.subscribe();
        let mut before = Vec::new();
        loop {
            let found = nearby(&seen.borrow_and_update(), self.shared.me);
            if found != before {
                on_change(found.clone());
                before = found;
            }
            if seen.changed().await.is_err() {
                return;
            }
        }
    }

    /// Reports which paired devices are on this network, now and on every
    /// change. A device that leaves without notice is listed until its record
    /// expires.
    pub async fn watch_reachable(&self, mut on_change: impl FnMut(Vec<(EndpointId, Medium)>)) {
        let mut seen = self.shared.seen.subscribe();
        let mut networks = NetworkCache::default();
        let mut before = None;
        loop {
            let found = self.shared.reachable(&seen.borrow_and_update());
            let found = if found.is_empty() {
                Vec::new()
            } else {
                let networks = networks.get().await;
                let medium = |(id, addrs)| (id, networks.towards(&addrs));
                found.into_iter().map(medium).collect()
            };
            if before.as_ref() != Some(&found) {
                on_change(found.clone());
                before = Some(found);
            }
            // Also looks again after a while, since the paired devices and the
            // tags to expect change too.
            let change = tokio::time::timeout(RECHECK_TIME, seen.changed());
            if matches!(change.await, Ok(Err(_))) {
                return;
            }
        }
    }

    /// Waits until a device appears on the network, or gets a new address.
    pub async fn wait_for(&self, id: EndpointId) {
        let mut seen = self.shared.seen.subscribe();
        let before = self.shared.addresses(&seen.borrow_and_update(), id);
        while seen.changed().await.is_ok() {
            let now = self.shared.addresses(&seen.borrow_and_update(), id);
            if !now.is_empty() && now != before {
                return;
            }
        }
        std::future::pending().await
    }

    /// Withdraws the record, so that others forget this device at once.
    pub fn stop(&self) {
        let _ = self.shared.daemon.shutdown();
    }
}

fn nearby(seen: &BTreeMap<String, Record>, me: EndpointId) -> Vec<PairedDevice> {
    let shown = seen.values().filter_map(|r| r.pairing.as_ref());
    let found: BTreeMap<EndpointId, &String> = shown
        .filter(|(id, _)| *id != me)
        .map(|(id, name)| (*id, name))
        .take(50)
        .collect();
    let device = |(id, name): (EndpointId, &String)| PairedDevice {
        id,
        name: name.clone(),
        key: None,
    };
    found.into_iter().map(device).collect()
}

/// Keeps the record up to date. Its random name changes with the tags, since
/// it would connect them otherwise.
///
/// The same record is announced again after a while: others forget it after 2
/// minutes, and may not have heard this device answer.
async fn announce(shared: Arc<Shared>, pace: Pace) {
    let mut current: Option<ServiceInfo> = None;
    loop {
        if let Some(info) = current.take() {
            let _ = shared.daemon.unregister(info.get_fullname());
        }
        let window = window_now();
        let info = record(&lock(&shared.announced), shared.me, &shared.sockets, window);
        if let Ok(Some(info)) = info {
            let mut own = lock(&shared.own);
            own.push_front(info.get_fullname().into());
            own.truncate(OWN_NAMES);
            drop(own);
            if shared.daemon.register(info.clone()).is_ok() {
                current = Some(info);
            }
        }
        let mut last = SystemTime::now();
        while window_now() == window {
            let asked = tokio::select! {
                () = tokio::time::sleep(pace.check) => false,
                () = shared.announce_again.notified() => true,
                () = shared.changed.notified() => break,
            };
            let now = SystemTime::now();
            if asked || due(last, now, pace.announce) {
                if let Some(info) = &current {
                    let _ = shared.daemon.register(info.clone());
                }
                last = now;
            }
        }
    }
}

/// Notes what others announce, and asks for it again after a while.
async fn listen(shared: Arc<Shared>, mut events: Receiver<ServiceEvent>, pace: Pace) {
    let mut last = SystemTime::now();
    loop {
        let asked = tokio::select! {
            event = events.recv_async() => match event {
                // Goes on below, so that many events cannot hold up the question.
                Ok(event) => {
                    shared.saw(event);
                    false
                }
                // It fell too far behind, or discovery has ended.
                Err(_) => true,
            },
            () = tokio::time::sleep(pace.check) => false,
            () = shared.ask_again.notified() => true,
        };
        let now = SystemTime::now();
        if !asked && !due(last, now, pace.ask) {
            continue;
        }
        last = now;
        // Starting anew is the only way to make the library ask at once.
        match shared.daemon.browse(SERVICE) {
            Ok(new) => {
                // What it had already reported, such as devices that left. It
                // ends once the library has switched to the new receiver.
                let old = std::mem::replace(&mut events, new);
                let rest = async {
                    while let Ok(event) = old.recv_async().await {
                        shared.saw(event);
                    }
                };
                let _ = tokio::time::timeout(Duration::from_secs(5), rest).await;
            }
            Err(mdns_sd::Error::DaemonShutdown) => return,
            // Too busy. Not at once, which would keep it busy.
            Err(_) => tokio::time::sleep(Duration::from_secs(1)).await,
        }
    }
}

/// Builds the record, or nothing if nobody should find this device.
fn record(
    announced: &Announced,
    me: EndpointId,
    sockets: &[SocketAddr],
    window: u64,
) -> Result<Option<ServiceInfo>> {
    if announced.peers.is_empty() && announced.name.is_none() {
        return Ok(None);
    }
    let port = |v4: bool| sockets.iter().find(|s| s.is_ipv4() == v4).map(|s| s.port());
    let mut text = vec![("v".to_owned(), VERSION.to_owned())];
    if let Some(port) = port(false) {
        text.push(("p6".into(), port.to_string()));
    }

    let peers = announced.peers.iter().take(MAX_ENTRIES * TAGS_PER_ENTRY);
    let mut tags: Vec<Tag> = peers.map(|(_, key)| key.tag(me, window)).collect();
    while tags.is_empty() || !tags.len().is_multiple_of(TAGS_PER_ENTRY) {
        tags.push(random()?);
    }
    // The order would tell which tags are real.
    tags.sort_unstable();
    for (i, tags) in tags.chunks(TAGS_PER_ENTRY).enumerate() {
        text.push((format!("t{i}"), tags.iter().map(|t| hex(t)).collect()));
    }

    if let Some(name) = &announced.name {
        let mut name = name.clone();
        while name.len() > MAX_NAME_LEN {
            name.pop();
        }
        text.push(("id".into(), me.to_string()));
        text.push(("n".into(), name));
    }

    let name = hex(&random::<8>()?);
    let host = format!("{}.local.", hex(&random::<8>()?));
    let port = port(true).unwrap_or_default();
    let mut info = ServiceInfo::new(SERVICE, &name, &host, (), port, &text[..])
        .map_err(Error::connection)?
        .enable_addr_auto();
    // Random names do not collide, so there is no need to ask first.
    info.set_requires_probe(false);
    info.set_host_ttl(TTL_SECS).map_err(Error::connection)?;
    info.set_other_ttl(TTL_SECS).map_err(Error::connection)?;
    Ok(Some(info))
}

/// Reads a record. Gives nothing for other versions and damaged records.
fn parse(service: &ResolvedService) -> Option<Record> {
    let get = |key: &str| service.get_property_val_str(key);
    if get("v") != Some(VERSION) {
        return None;
    }
    let tags = (0..MAX_ENTRIES)
        .map_while(|i| get(&format!("t{i}")))
        .flat_map(parse_tags)
        .collect();
    let id = get("id").and_then(|id| id.parse().ok());
    let pairing = id.map(|id| (id, clean_name(get("n").unwrap_or_default())));
    let port6 = get("p6").and_then(|p| p.parse().ok());
    let addrs = service.get_addresses().iter().filter_map(|ip| match ip {
        // iroh 1.7.0 forgets the interface that these belong to, so they never work.
        // If the first packet to arrive uses one, the whole connection fails, even
        // if other addresses would work.
        ScopedIp::V6(v6) if v6.addr().is_unicast_link_local() => None,
        ScopedIp::V6(v6) => Some(SocketAddr::from((*v6.addr(), port6?))),
        ip => match ip.to_ip_addr() {
            IpAddr::V4(v4) => Some(SocketAddr::from((v4, service.get_port()))),
            IpAddr::V6(_) => None,
        },
    });
    let addrs = addrs.filter(|a| a.port() != 0).take(MAX_ADDRS).collect();
    Some(Record {
        tags,
        pairing,
        addrs,
    })
}

fn parse_tags(text: &str) -> Vec<Tag> {
    let digit = |b: u8| char::from(b).to_digit(16).map(|d| d as u8);
    let tag = |hex: &[u8]| {
        let mut tag = [0; 16];
        for (byte, pair) in tag.iter_mut().zip(hex.as_chunks::<2>().0) {
            *byte = digit(pair[0])? << 4 | digit(pair[1])?;
        }
        Some(tag)
    };
    text.as_bytes()
        .as_chunks::<32>()
        .0
        .iter()
        .filter_map(|t| tag(t))
        .collect()
}

impl Shared {
    fn saw(&self, event: ServiceEvent) {
        match event {
            ServiceEvent::ServiceResolved(service) => {
                let Some(record) = parse(&service) else {
                    return;
                };
                let name = service.get_fullname().to_owned();
                if lock(&self.own).contains(&name) {
                    return;
                }
                self.seen.send_if_modified(|seen| {
                    if seen.len() >= MAX_RECORDS && !seen.contains_key(&name) {
                        return false;
                    }
                    let old = seen.insert(name, record.clone());
                    let changed = old != Some(record);
                    if changed {
                        // Before anyone can see the record.
                        *lock(&self.last_record) = Some(SystemTime::now());
                    }
                    changed
                });
            }
            ServiceEvent::ServiceRemoved(_, name) => {
                self.seen
                    .send_if_modified(|seen| seen.remove(&name).is_some());
            }
            _ => {}
        }
    }

    fn reachable(
        &self,
        seen: &BTreeMap<String, Record>,
    ) -> Vec<(EndpointId, BTreeSet<SocketAddr>)> {
        let peers: Vec<EndpointId> = lock(&self.announced).peers.iter().map(|p| p.0).collect();
        let found = peers.into_iter().map(|id| (id, self.addresses(seen, id)));
        found.filter(|(_, addrs)| !addrs.is_empty()).collect()
    }

    /// The names of the records that the screen shows: those of paired devices,
    /// and some that are ready to pair. Strangers cannot make it many more.
    fn known(&self) -> Vec<String> {
        let seen = self.seen.borrow();
        let peers: Vec<EndpointId> = lock(&self.announced).peers.iter().map(|p| p.0).collect();
        let paired = peers.into_iter().flat_map(|id| self.records_of(&seen, id));
        let mut names: BTreeSet<&String> = paired.map(|(name, _)| name).collect();
        let pairing = seen.iter().filter(|(_, r)| r.pairing.is_some());
        names.extend(pairing.map(|(name, _)| name).take(20));
        names.into_iter().cloned().collect()
    }

    /// Where a device is, if one of the records is from it.
    fn addresses(&self, seen: &BTreeMap<String, Record>, id: EndpointId) -> BTreeSet<SocketAddr> {
        let records = self.records_of(seen, id).into_iter();
        records.flat_map(|(_, r)| r.addrs.iter().copied()).collect()
    }

    fn records_of<'a>(
        &self,
        seen: &'a BTreeMap<String, Record>,
        id: EndpointId,
    ) -> Vec<(&'a String, &'a Record)> {
        let announced = lock(&self.announced);
        let key = announced.peers.iter().find(|(peer, _)| *peer == id);
        let now = window_now();
        // The clocks of the two devices may differ a little.
        let expected: Vec<Tag> = key.map_or_else(Vec::new, |(_, key)| {
            let windows = now.saturating_sub(1)..=now.saturating_add(1);
            windows.map(|w| key.tag(id, w)).collect()
        });
        let from_it = |(_, r): &(&String, &Record)| {
            let shown = r.pairing.as_ref().is_some_and(|(shown, _)| *shown == id);
            shown || r.tags.iter().any(|t| expected.contains(t))
        };
        seen.iter().filter(from_it).collect()
    }
}

struct Lookup(Arc<Shared>);

impl fmt::Debug for Lookup {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Lookup")
    }
}

impl AddressLookup for Lookup {
    fn resolve(
        &self,
        id: EndpointId,
    ) -> Option<BoxStream<std::result::Result<Item, address_lookup::Error>>> {
        let shared = self.0.clone();
        let seen = shared.seen.subscribe();
        let deadline = Instant::now() + LOOKUP_TIME;
        let start = (shared, seen, BTreeSet::new());
        // Gives the addresses each time they change, until the time is up.
        let found = stream::unfold(start, move |(shared, mut seen, before)| async move {
            loop {
                let addrs = shared.addresses(&seen.borrow_and_update(), id);
                if !addrs.is_empty() && addrs != before {
                    let info = EndpointInfo::new(id).with_ip_addrs(addrs.iter().copied().collect());
                    let item = Item::new(info, "sharelink-mdns", None);
                    return Some((Ok(item), (shared, seen, addrs)));
                }
                match tokio::time::timeout_at(deadline, seen.changed()).await {
                    Ok(Ok(())) => {}
                    _ => return None,
                }
            }
        });
        Some(Box::pin(found))
    }
}

fn window_now() -> u64 {
    let now = SystemTime::now().duration_since(UNIX_EPOCH);
    now.unwrap_or_default().as_secs() / WINDOW_SECS
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn id() -> EndpointId {
        iroh::SecretKey::generate().public()
    }

    fn peers(count: usize) -> Vec<(EndpointId, DiscoveryKey)> {
        let key = || DiscoveryKey::from_bytes(random().unwrap());
        (0..count).map(|_| (id(), key())).collect()
    }

    fn build(announced: &Announced, me: EndpointId, window: u64) -> ResolvedService {
        let sockets = ["0.0.0.0:4000", "[::]:6000"].map(|s| s.parse().unwrap());
        let info = record(announced, me, &sockets, window).unwrap().unwrap();
        info.as_resolved_service()
    }

    /// Everything in a record that others can read, except ports.
    fn visible(service: &ResolvedService) -> BTreeSet<String> {
        let tags = parse(service).unwrap().tags;
        let mut all: BTreeSet<String> = tags.iter().map(|t| hex(t)).collect();
        all.insert(service.get_fullname().into());
        all.insert(service.get_hostname().into());
        all
    }

    #[test]
    fn only_the_right_device_recognises_a_tag() {
        let (me, all) = (id(), peers(3));
        let announced = Announced {
            peers: all.clone(),
            name: None,
        };
        let tags = parse(&build(&announced, me, 5)).unwrap().tags;
        for (_, key) in &all {
            assert!(tags.contains(&key.tag(me, 5)));
            assert!(!tags.contains(&key.tag(me, 6)), "another time");
        }
        let (other, key) = &all[0];
        assert!(!tags.contains(&key.tag(*other, 5)), "another direction");
        assert!(!tags.contains(&peers(1)[0].1.tag(me, 5)), "a stranger");
    }

    #[test]
    fn records_of_two_windows_have_nothing_in_common() {
        let me = id();
        let announced = Announced {
            peers: peers(9),
            name: None,
        };
        let (first, second) = (build(&announced, me, 5), build(&announced, me, 6));
        assert!(visible(&first).is_disjoint(&visible(&second)));
        for service in [first, second] {
            let text = format!("{service:?}");
            assert!(!text.contains(&me.to_string()));
            assert!(
                announced
                    .peers
                    .iter()
                    .all(|(p, _)| !text.contains(&p.to_string()))
            );
        }
    }

    #[test]
    fn the_number_of_paired_devices_is_hidden() {
        for (count, shown) in [(1, 7), (7, 7), (8, 14), (500, 112)] {
            let announced = Announced {
                peers: peers(count),
                name: None,
            };
            assert_eq!(
                parse(&build(&announced, id(), 1)).unwrap().tags.len(),
                shown
            );
        }
    }

    #[test]
    fn nothing_is_announced_without_a_reason() {
        let nothing = record(&Announced::default(), id(), &[], 1).unwrap();
        assert!(nothing.is_none());
    }

    #[test]
    fn a_device_shows_itself_only_while_pairing() {
        let me = id();
        let mut announced = Announced {
            peers: peers(1),
            name: Some("é".repeat(300)),
        };
        let (shown, name) = parse(&build(&announced, me, 1)).unwrap().pairing.unwrap();
        assert_eq!(shown, me);
        assert!(name.starts_with('é'));
        announced.name = None;
        assert_eq!(parse(&build(&announced, me, 1)).unwrap().pairing, None);
    }

    #[test]
    fn link_local_addresses_are_ignored() {
        let text = [("v", VERSION), ("p6", "6000")];
        let ips = "10.0.0.1,fe80::1,fd00::1";
        let info = ServiceInfo::new(SERVICE, "x", "x.local.", ips, 4000, &text[..]).unwrap();
        let addrs = parse(&info.as_resolved_service()).unwrap().addrs;
        let expected = ["10.0.0.1:4000", "[fd00::1]:6000"].map(|a| a.parse().unwrap());
        assert_eq!(addrs, BTreeSet::from(expected));
    }

    #[test]
    fn damaged_tags_are_ignored() {
        let good = "00112233445566778899aabbccddeeff";
        assert_eq!(parse_tags(good)[0][15], 0xff);
        assert_eq!(parse_tags(&format!("{good}{good}")).len(), 2);
        let odd = "é".repeat(16);
        for bad in ["", "0", &good[1..], &good.replace('0', "g"), &odd] {
            assert!(parse_tags(bad).is_empty(), "{bad}");
        }
    }

    /// A computer whose next question is far away: it hears announcements, but
    /// asks for nothing.
    fn listener(port: u16) -> (ServiceDaemon, mdns_sd::Receiver<ServiceEvent>) {
        let daemon = ServiceDaemon::new_with_port(port).unwrap();
        daemon.accept_unsolicited(true).unwrap();
        let events = daemon.browse_cache(SERVICE).unwrap();
        (daemon, events)
    }

    /// Waits until the listener hears this device. False if the time is up.
    async fn hears(
        events: &mdns_sd::Receiver<ServiceEvent>,
        key: &DiscoveryKey,
        from: EndpointId,
        limit: Duration,
    ) -> bool {
        let heard = async {
            while let Ok(event) = events.recv_async().await {
                let ServiceEvent::ServiceResolved(service) = event else {
                    continue;
                };
                let tags = parse(&service).map(|r| r.tags).unwrap_or_default();
                let now = window_now();
                if [now - 1, now]
                    .iter()
                    .any(|w| tags.contains(&key.tag(from, *w)))
                {
                    return true;
                }
            }
            false
        };
        tokio::time::timeout(limit, heard).await.unwrap_or(false)
    }

    /// A device that announced itself 8 seconds ago, so that a new listener has
    /// missed it. It asks after 0, 1, 3, 7 and 15 seconds, and hears and answers
    /// its own questions, so it is quiet now for almost 7 seconds.
    ///
    /// Each test needs a port of its own. Questions from another test would make
    /// the device answer too.
    async fn announced_before(port: u16, pace: Pace) -> (Discovery, EndpointId, DiscoveryKey) {
        let (me, peer) = (id(), peers(1).remove(0));
        let sockets = vec!["0.0.0.0:4000".parse().unwrap()];
        let daemon = ServiceDaemon::new_with_port(port).unwrap();
        let discovery = Discovery::start_with(me, sockets, daemon, pace).unwrap();
        let device = PairedDevice {
            id: peer.0,
            name: "peer".into(),
            key: Some(peer.1.clone()),
        };
        discovery.set_paired(&[device]);
        tokio::time::sleep(Duration::from_secs(8)).await;
        (discovery, me, peer.1)
    }

    #[tokio::test(flavor = "multi_thread")]
    #[cfg_attr(not(target_os = "linux"), ignore = "needs multicast")]
    async fn a_device_that_comes_back_is_heard_without_being_asked() {
        let (phone, me, key) = announced_before(5401, Pace::default()).await;
        let (_laptop, events) = listener(5401);
        let quiet = Duration::from_secs(1);
        assert!(!hears(&events, &key, me, quiet).await, "heard too soon");
        phone.refresh();
        let limit = Duration::from_secs(4);
        assert!(hears(&events, &key, me, limit).await, "not heard");
    }

    #[tokio::test(flavor = "multi_thread")]
    #[cfg_attr(not(target_os = "linux"), ignore = "needs multicast")]
    async fn a_device_is_announced_again_and_again() {
        let pace = Pace {
            check: Duration::from_millis(200),
            announce: Duration::from_secs(3),
            ..Pace::default()
        };
        let (_phone, me, key) = announced_before(5402, pace).await;
        let (_laptop, events) = listener(5402);
        let limit = Duration::from_secs(5);
        assert!(hears(&events, &key, me, limit).await, "not heard");
    }

    #[tokio::test(flavor = "multi_thread")]
    #[cfg_attr(not(target_os = "linux"), ignore = "needs multicast")]
    async fn looking_again_asks_at_once() {
        let (laptop, ..) = announced_before(5403, Pace::default()).await;
        let asked = || async {
            let counts = laptop.shared.daemon.get_metrics().unwrap();
            let counts = counts.recv_async().await.unwrap();
            counts.get("browse").copied().unwrap_or(0)
        };
        let before = asked().await;
        assert_eq!(before, 4);
        laptop.refresh();
        tokio::time::sleep(Duration::from_millis(500)).await;
        // On its own, it would ask again only in 6 seconds.
        assert!(asked().await > before, "did not ask");
    }

    #[tokio::test(flavor = "multi_thread")]
    #[cfg_attr(not(target_os = "linux"), ignore = "needs multicast")]
    async fn looking_again_forgets_only_devices_that_are_gone() {
        let key = DiscoveryKey::from_bytes(random().unwrap());
        let ids = [id(), id(), id()];
        let [laptop, here, gone] = ids.map(|me| {
            let daemon = ServiceDaemon::new_with_port(5405).unwrap();
            let sockets = vec!["0.0.0.0:4000".parse().unwrap()];
            Discovery::start_with(me, sockets, daemon, Pace::default()).unwrap()
        });
        let device = |id| PairedDevice {
            id,
            name: "peer".into(),
            key: Some(key.clone()),
        };
        laptop.set_paired(&[device(ids[1]), device(ids[2])]);
        here.set_paired(&[device(ids[0])]);
        gone.set_paired(&[device(ids[0])]);
        let reachable = || {
            let seen = laptop.shared.seen.borrow();
            let found = laptop.shared.reachable(&seen);
            found.into_iter().map(|(id, _)| id).collect::<Vec<_>>()
        };
        tokio::time::sleep(Duration::from_secs(3)).await;
        assert_eq!(reachable(), [ids[1], ids[2]]);

        // It leaves the network without a word.
        let everywhere = mdns_sd::IfKind::All;
        gone.shared.daemon.disable_interface(everywhere).unwrap();
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert_eq!(reachable(), [ids[1], ids[2]]);
        laptop.refresh();
        tokio::time::sleep(VERIFY_TIME + Duration::from_secs(3)).await;
        assert_eq!(reachable(), [ids[1]]);
    }

    /// Like a phone whose app is hidden for longer than others remember it, and
    /// then shown again. Only the phone looks again then, as in the app.
    #[tokio::test(flavor = "multi_thread")]
    #[cfg_attr(not(target_os = "linux"), ignore = "needs multicast")]
    async fn both_sides_hear_each_other_after_a_phone_returns() {
        let key = DiscoveryKey::from_bytes(random().unwrap());
        let ids = [id(), id()];
        let [laptop, phone] = ids.map(|me| {
            let daemon = ServiceDaemon::new_with_port(5406).unwrap();
            let sockets = vec!["0.0.0.0:4000".parse().unwrap()];
            Discovery::start_with(me, sockets, daemon, Pace::default()).unwrap()
        });
        let device = |id| PairedDevice {
            id,
            name: "peer".into(),
            key: Some(key.clone()),
        };
        laptop.set_paired(&[device(ids[1])]);
        phone.set_paired(&[device(ids[0])]);
        let hears = |who: &Discovery| {
            let seen = who.shared.seen.borrow();
            !who.shared.reachable(&seen).is_empty()
        };
        let state = || (hears(&laptop), hears(&phone));
        let becomes = async |wanted: (bool, bool), limit: Duration| {
            let start = Instant::now();
            while state() != wanted && start.elapsed() < limit {
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            assert_eq!(state(), wanted, "(laptop hears, phone hears)");
        };
        becomes((true, true), Duration::from_secs(5)).await;

        let everywhere = || mdns_sd::IfKind::All;
        phone.shared.daemon.disable_interface(everywhere()).unwrap();
        tokio::time::sleep(Duration::from_secs(1)).await;
        // Both forget the other one now instead of after 2 minutes.
        laptop.refresh();
        phone.refresh();
        becomes((false, false), VERIFY_TIME + Duration::from_secs(5)).await;

        phone.shared.daemon.enable_interface(everywhere()).unwrap();
        phone.refresh();
        becomes((true, true), Duration::from_secs(5)).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    #[cfg_attr(not(target_os = "linux"), ignore = "needs multicast")]
    async fn diagnostics_tell_what_was_heard_and_announced() {
        let start = || {
            let daemon = ServiceDaemon::new_with_port(5404).unwrap();
            let sockets = vec!["0.0.0.0:4000".parse().unwrap()];
            Discovery::start_with(id(), sockets, daemon, Pace::default()).unwrap()
        };
        let (a, b) = (start(), start());
        let before = a.diagnostics().await;
        assert_eq!(before.problem, None);
        assert_eq!((before.records, before.last_record), (0, None));
        assert_eq!(before.last_announcement, None);

        // It hears its own records too, which do not count.
        a.show(Some("A"));
        tokio::time::sleep(Duration::from_secs(3)).await;
        // Also not one that arrives after it was replaced.
        let old = lock(&a.shared.own).front().unwrap().clone();
        a.show(Some("A again"));
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_ne!(lock(&a.shared.own).front(), Some(&old));
        let text = [("v", VERSION)];
        let name = old.split('.').next().unwrap();
        let ip = "192.168.1.20";
        let late = ServiceInfo::new(SERVICE, name, "x.local.", ip, 4000, &text[..]).unwrap();
        let late = Box::new(late.as_resolved_service());
        assert_eq!(late.get_fullname(), old);
        a.shared.saw(ServiceEvent::ServiceResolved(late));
        let alone = a.diagnostics().await;
        assert!(alone.last_announcement.is_some());
        assert_eq!((alone.records, alone.last_record), (0, None));

        b.show(Some("B"));
        let mut seen = a.shared.seen.subscribe();
        let heard = seen.wait_for(|seen| seen.len() == 1);
        let heard = tokio::time::timeout(Duration::from_secs(10), heard).await;
        drop(heard.expect("not heard").unwrap());
        let both = a.diagnostics().await;
        assert_eq!(both.records, 1);
        assert!(both.last_record >= alone.last_announcement);
        let own = |i: &NetworkInterface| i.addresses.iter().all(IpAddr::is_loopback);
        assert!(!both.interfaces.iter().any(own));

        a.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert!(a.diagnostics().await.problem.is_some());
    }

    #[test]
    fn a_changed_clock_does_not_stop_the_announcements() {
        let now = SystemTime::now();
        let every = Duration::from_secs(45);
        assert!(!due(now, now + Duration::from_secs(44), every));
        assert!(due(now, now + Duration::from_secs(45), every));
        assert!(due(now, now - Duration::from_secs(3600), every));
    }

    #[test]
    fn the_key_is_not_printed() {
        let key = DiscoveryKey::from_bytes([0xab; 32]);
        assert_eq!(format!("{key:?}"), "DiscoveryKey(hidden)");
    }
}
