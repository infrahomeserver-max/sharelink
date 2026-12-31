//! Everything the app does, without any screens. The app calls methods, and
//! shows the events it receives.

use crate::download::{Source, TEST_SERVER, download};
use crate::install::Place;
use crate::lan::{Lan, is_private, parse_address};
use crate::update::Version;
use crate::{
    ConnectionNews, DeviceInfo, HistoryEntry, LONGEST_WAIT, Removed, Settings, Store, Unsent,
    UpdateStep, Updates, connect_to_pair, remove_old_transfers, send_until_done, update,
};
use sharelink_net::{
    About, Attempt, Connection, Continues, Diagnostics, EndpointId, Error, Inbound, IncomingOffer,
    Invite, LAN_PORT, Link, Medium, Names, NetworkReport, Node, OnProgress, OpenInvite,
    PairRequest, PairedDevice, SecretKey, SourceFile, answer_asked, answer_pairing, answers_at,
    ask_to_continue, cancel, gateways, pair_by_code, pair_by_link, peer_addresses,
    receive_or_pause, refuse_unpaired, tell_removed, temporary_name, transfer_id, watch_link,
};
use std::collections::{BTreeMap, HashMap};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender, unbounded_channel};
use tokio::sync::{Notify, Semaphore, oneshot};
use tokio::task::{AbortHandle, JoinSet};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);
const PROGRESS_INTERVAL: Duration = Duration::from_millis(100);
const CLEANUP_INTERVAL: Duration = Duration::from_secs(24 * 3600);
/// File names included with a question. The full number is given separately.
const NAMES_SHOWN: usize = 100;

type Result<T> = std::result::Result<T, String>;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    /// Nearby devices that are ready to pair. Replaces the previous list.
    Nearby(Vec<PairedDevice>),
    /// Paired devices that are on this network. Replaces the previous list.
    /// Others may still be reached by an address they used before.
    Reachable(Vec<(EndpointId, Medium)>),
    /// How the connection of a running transfer runs, about once a second.
    Link {
        transfer: u32,
        link: Link,
    },
    /// Answer with `Engine::answer`. With a code, ask whether it matches.
    PairQuestion {
        question: u32,
        name: String,
        code: Option<String>,
    },
    /// Answer with `Engine::answer`.
    OfferQuestion {
        question: u32,
        from: String,
        names: Vec<String>,
        file_count: u32,
        total: u64,
    },
    /// The question needs no answer any more.
    QuestionClosed {
        question: u32,
    },
    /// Names need not be unique, so the ID says which device is new.
    Paired {
        id: EndpointId,
        name: String,
    },
    PairingFailed {
        message: String,
    },
    /// A paired device has a new name, platform or version, or has removed this
    /// one.
    DevicesChanged,
    /// Sent again with the same number when a transfer resumes.
    Started {
        transfer: u32,
        incoming: bool,
        /// Names need not be unique, so the ID says which device it is.
        id: EndpointId,
        peer: String,
        label: String,
        total: u64,
        /// Links and special files, which are not sent.
        skipped: u32,
    },
    Progress {
        transfer: u32,
        done: u64,
    },
    /// The connection was lost. The transfer continues once it is back.
    Waiting {
        transfer: u32,
        /// Whether `Engine::resume` can help. Not while it is trying already.
        can_resume: bool,
    },
    /// Paused on either device. What arrived is kept. Continues with
    /// `Engine::resume`. A reason is given if no user did it here.
    Paused {
        transfer: u32,
        reason: Option<String>,
        /// False for a receiver whose sender has an older version or no longer
        /// has the transfer.
        can_resume: bool,
    },
    Finished {
        transfer: u32,
        /// The received files.
        paths: Vec<PathBuf>,
        /// Only for a transfer this device sent, since a receiver cannot tell.
        network: Option<NetworkReport>,
    },
    Failed {
        transfer: u32,
        message: String,
    },
    /// Partly received files were deleted, because nothing had arrived for
    /// them in 7 days. Sending them again starts over.
    RemovedOld {
        files: u32,
        bytes: u64,
    },
}

type TransferKey = (EndpointId, [u8; 16]);

/// Shows progress, and has the latest number, which may not have been shown.
type Shown = (OnProgress, Arc<AtomicU64>);

/// An incoming transfer the user has accepted.
struct Accepted {
    number: u32,
    /// Counts connections, so that an old one cannot report over a newer one.
    attempt: u32,
    conn: Connection,
    /// Tells the task that receives to pause.
    pause: Arc<Notify>,
    /// Paused by the user here.
    paused: bool,
    /// Whether files are arriving now.
    running: bool,
    /// Whether the sender can be asked to continue.
    can_continue: bool,
    asking: Option<Asking>,
}

/// Asks a sender to continue, until this is dropped.
struct Asking(AbortHandle);

impl Drop for Asking {
    fn drop(&mut self) {
        self.0.abort();
    }
}

/// A transfer being sent.
struct Outgoing {
    task: AbortHandle,
    pause: Arc<Notify>,
    key: TransferKey,
    /// Paused by the user here, and not on the other device.
    paused_here: Arc<AtomicBool>,
}

/// What is needed to send a paused transfer again.
struct PausedSend {
    to: EndpointId,
    files: Vec<SourceFile>,
    started: Event,
    transfer_id: [u8; 16],
    /// The receiver may not continue what the user paused here.
    paused_here: bool,
}

/// When paired devices were on this network.
#[derive(Default)]
struct Seen {
    present: Vec<EndpointId>,
    last: HashMap<EndpointId, u64>,
}

impl Seen {
    /// Those that were there until now, or are there now, were seen now.
    fn update(&mut self, present: Vec<EndpointId>, now: u64) {
        for id in self.present.iter().chain(&present) {
            self.last.insert(*id, now);
        }
        self.present = present;
    }
}

struct Inner {
    node: Node,
    /// Why the fixed port is not used, although it should be.
    lan_problem: Option<String>,
    seen: Mutex<Seen>,
    store: Mutex<Store>,
    settings: Mutex<Settings>,
    events: UnboundedSender<Event>,
    next_number: AtomicU32,
    questions: Mutex<HashMap<u32, oneshot::Sender<bool>>>,
    invite: Mutex<Option<Arc<OpenInvite>>>,
    /// What strangers see while the pairing screen is open.
    shown_name: Mutex<Option<String>>,
    /// One pairing at a time, so that strangers cannot flood the screen.
    pairing: tokio::sync::Mutex<()>,
    addresses: Mutex<HashMap<EndpointId, Vec<SocketAddr>>>,
    accepted: Mutex<HashMap<TransferKey, Accepted>>,
    sending: Mutex<HashMap<u32, Outgoing>>,
    paused_sends: Mutex<HashMap<u32, PausedSend>>,
    /// What the history will say about transfers that have not ended.
    unfinished: Mutex<HashMap<u32, HistoryEntry>>,
    /// Everything being sent, also when paused. Kept on disk too.
    unsent: Mutex<BTreeMap<u32, Unsent>>,
    /// Held while an update is downloaded or prepared.
    updating: tokio::sync::Mutex<()>,
    cancel_update: Notify,
    /// What tests use instead of the network's own.
    gateways: Mutex<Option<Vec<SocketAddr>>>,
}

/// What the pairing screen shows about this device.
pub struct OwnInvite {
    pub link: String,
    /// Temporary name that others see in their list of nearby devices.
    pub name: String,
}

/// With `lan`, on the fixed port. If that is in use, transfers must still work,
/// so any other port is used. Then also returns the reason.
async fn start_node(key: SecretKey, mdns: bool, lan: bool) -> Result<(Node, Option<String>)> {
    if !lan {
        return Ok((Node::start(key, mdns).await.map_err(text)?, None));
    }
    // On Android, this can be the next core in the same process. What was still
    // waiting in the one before it ends within milliseconds.
    let limit = Instant::now() + Duration::from_secs(1);
    let problem = loop {
        match Node::start_on(key.clone(), mdns, LAN_PORT).await {
            Ok(node) => return Ok((node, None)),
            Err(e) if Instant::now() > limit => break e,
            Err(_) => tokio::time::sleep(Duration::from_millis(20)).await,
        }
    };
    let node = Node::start(key, mdns).await.map_err(text)?;
    let problem = format!("UDP port {LAN_PORT} cannot be used ({problem})");
    Ok((node, Some(problem)))
}

#[derive(Clone)]
pub struct Engine(Arc<Inner>);

impl Engine {
    /// Starts listening, with the key from `Store::key`. Loading it is left to
    /// the caller, who must be able to handle one that is unreadable.
    pub async fn start(
        store: Store,
        key: SecretKey,
        mdns: bool,
    ) -> Result<(Self, UnboundedReceiver<Event>)> {
        let settings = store.settings().map_err(text)?;
        let (node, lan_problem) = start_node(key, mdns, settings.lan_access).await?;
        node.set_paired(&store.devices().map_err(text)?);
        node.set_name(&settings.name);
        // Numbered at once, so that nothing sent meanwhile replaces them.
        let unsent: BTreeMap<u32, Unsent> = (1..).zip(store.unsent().map_err(text)?).collect();
        let next_number = AtomicU32::new(unsent.len() as u32 + 1);
        let seen = Seen {
            present: Vec::new(),
            last: store.last_seen(),
        };
        let (events, receiver) = unbounded_channel();
        let engine = Self(Arc::new(Inner {
            node,
            lan_problem,
            seen: Mutex::new(seen),
            store: Mutex::new(store),
            settings: Mutex::new(settings),
            events,
            next_number,
            questions: Mutex::default(),
            invite: Mutex::default(),
            shown_name: Mutex::default(),
            pairing: tokio::sync::Mutex::default(),
            addresses: Mutex::default(),
            accepted: Mutex::default(),
            sending: Mutex::default(),
            paused_sends: Mutex::default(),
            unfinished: Mutex::default(),
            unsent: Mutex::new(unsent.clone()),
            updating: tokio::sync::Mutex::default(),
            cancel_update: Notify::new(),
            gateways: Mutex::default(),
        }));
        tokio::spawn(engine.clone().restore(unsent));
        tokio::spawn(engine.clone().accept_all());
        tokio::spawn(engine.clone().remove_old_daily());
        tokio::spawn({
            let engine = engine.clone();
            async move {
                let node = engine.0.node.clone();
                node.watch_nearby(|found| engine.emit(Event::Nearby(found)))
                    .await;
            }
        });
        tokio::spawn({
            let engine = engine.clone();
            async move {
                let node = engine.0.node.clone();
                node.watch_reachable(|found| {
                    engine.saw(found.iter().map(|(id, _)| *id).collect());
                    engine.emit(Event::Reachable(found));
                })
                .await;
            }
        });
        Ok((engine, receiver))
    }

    pub fn id(&self) -> EndpointId {
        self.0.node.id()
    }

    pub fn sockets(&self) -> Vec<SocketAddr> {
        self.0.node.sockets()
    }

    pub fn devices(&self) -> Result<Vec<PairedDevice>> {
        lock(&self.0.store).devices().map_err(text)
    }

    /// What paired devices said about themselves, if they said anything.
    pub fn about_devices(&self) -> HashMap<EndpointId, DeviceInfo> {
        lock(&self.0.store).about()
    }

    /// Takes over what a paired device says about itself.
    fn met(&self, id: EndpointId, about: &About) {
        // Only for the screen, so a transfer goes on if this fails.
        let changed = lock(&self.0.store).met(id, about);
        if changed.unwrap_or(false) {
            self.emit(Event::DevicesChanged);
        }
    }

    /// Notes that a paired device has removed this one. It stays in the list
    /// until the user removes it.
    fn removed_by(&self, id: EndpointId) {
        let changed = lock(&self.0.store).mark_removed(id, true);
        if changed.unwrap_or(false) {
            self.emit(Event::DevicesChanged);
        }
    }

    /// Tells a device that it was removed, if it can be reached now. Otherwise
    /// it finds out when it next tries to connect.
    async fn tell_removed(self, id: EndpointId, typed: Option<SocketAddr>) {
        let tell = async {
            let addrs = self.addresses_with(id, typed).await;
            let conn = self.0.node.connect(id, &addrs).await?;
            // The user may have paired them again meanwhile.
            match lock(&self.0.store).is_paired(id) {
                Ok(false) => {}
                _ => return Ok(()),
            }
            tell_removed(&conn).await
        };
        let _ = tokio::time::timeout(CONNECT_TIMEOUT, tell).await;
        // Only now, since the device can be found only until then.
        if let Ok(devices) = self.devices() {
            self.0.node.set_paired(&devices);
        }
    }

    /// Removes a paired device. From now on, it is refused.
    pub fn unpair(&self, id: EndpointId) -> Result<()> {
        let knows = self
            .about_devices()
            .get(&id)
            .is_some_and(|info| info.removed_us);
        // Before it is forgotten.
        let typed = self.typed_address(id);
        lock(&self.0.store).remove(id).map_err(text)?;
        if knows {
            self.0.node.set_paired(&self.devices()?);
        } else {
            tokio::spawn(self.clone().tell_removed(id, typed));
        }
        // Ends all transfers with the device, in both directions.
        let mut numbers: Vec<u32> = lock(&self.0.accepted)
            .iter()
            .filter(|((peer, _), _)| *peer == id)
            .map(|(_, a)| a.number)
            .collect();
        let unsent = lock(&self.0.unsent);
        numbers.extend(unsent.iter().filter(|(_, u)| u.to == id).map(|(n, _)| n));
        drop(unsent);
        for number in numbers {
            self.cancel(number);
        }
        Ok(())
    }

    /// Adds an address to try for a device that is not found automatically.
    pub fn add_address(&self, id: EndpointId, addr: SocketAddr) {
        let mut all = lock(&self.0.addresses);
        let list = all.entry(id).or_default();
        if !list.contains(&addr) {
            list.push(addr);
        }
    }

    /// How other devices can reach this one by address.
    pub fn lan(&self) -> Lan {
        let on_port = |addr: &SocketAddr| addr.port() == LAN_PORT;
        let active = self.sockets().iter().any(on_port);
        let mut addresses = self.0.node.addresses();
        addresses.retain(|a| on_port(a) && is_private(a.ip()) && !a.ip().is_loopback());
        // IPv4 first, which is easier to type.
        addresses.sort_unstable();
        addresses.dedup();
        Lan {
            active,
            problem: self.0.lan_problem.clone(),
            addresses,
        }
    }

    /// The address that the user typed in for a paired device.
    pub fn saved_address(&self, id: EndpointId) -> Option<SocketAddr> {
        lock(&self.0.store).addresses().remove(&id)
    }

    /// Keeps an address for a paired device. An empty text removes it.
    pub fn set_address(&self, id: EndpointId, address: &str) -> Result<()> {
        let addr = match address.trim() {
            "" => None,
            address => Some(parse_address(address)?),
        };
        let store = lock(&self.0.store);
        if !store.is_paired(id).map_err(text)? {
            return Err("this device is not paired".into());
        }
        store.set_address(id, addr).map_err(text)
    }

    /// Whether a paired device answers at the address the user typed in, and has
    /// the right key. Its user does not notice.
    pub async fn try_address(&self, id: EndpointId) -> Result<()> {
        if !self.settings().lan_access {
            return Err("connecting by address is turned off in Settings".into());
        }
        let addr = self.saved_address(id).ok_or("there is no address")?;
        if answers_at(id, addr).await {
            Ok(())
        } else {
            Err("the device does not answer at this address".into())
        }
    }

    pub fn settings(&self) -> Settings {
        lock(&self.0.settings).clone()
    }

    /// Saves the settings. They apply to the next pairing and transfer.
    pub fn set_settings(&self, settings: Settings) -> Result<()> {
        if !settings.folder.is_dir() {
            return Err("this folder does not exist".into());
        }
        let store = lock(&self.0.store);
        store.save_settings(&settings).map_err(text)?;
        // Saving cleans the name.
        let settings = store.settings().map_err(text)?;
        self.0.node.set_name(&settings.name);
        *lock(&self.0.settings) = settings;
        Ok(())
    }

    /// What is known about newer versions, without asking anyone.
    pub fn updates(&self) -> Result<Updates> {
        let state = lock(&self.0.store).update_state().map_err(text)?;
        Ok(state.shown())
    }

    /// Turns the automatic check on or off. The user has then been told.
    pub fn set_automatic_updates(&self, on: bool) -> Result<()> {
        let store = lock(&self.0.store);
        let mut state = store.update_state().map_err(text)?;
        state.automatic = on;
        state.told = true;
        store.save_update_state(&state).map_err(text)
    }

    /// Asks GitHub for the newest version. An automatic check does so only if
    /// it is on, and at most once a day.
    pub async fn check_for_update(&self, automatic: bool) -> Result<Updates> {
        update::check(&self.0.store, unix_now(), automatic, update::ask_github()).await
    }

    /// Whether this app can install a newer version itself. Not for a test
    /// build, nor in a folder that needs more rights.
    pub fn can_update(&self) -> bool {
        let release = !sharelink_net::VERSION.contains('-') || TEST_SERVER.is_some();
        let android = cfg!(target_os = "android");
        release && (android || Place::here().is_some_and(|p| p.is_writable()))
    }

    /// Whether the app should start an update without a tap, which only the test
    /// in `scripts/ci-update-test.sh` needs. False in every other build.
    pub fn is_update_test(&self) -> bool {
        TEST_SERVER.is_some() && !cfg!(target_os = "android")
    }

    /// Downloads the newer version that a check has found, and prepares it. Only
    /// after the user has asked for it. On Android, returns the file to install.
    /// On a computer, `begin_update` comes next. `None` if it was cancelled.
    pub async fn get_update(
        &self,
        on_step: impl Fn(UpdateStep) + Send + Sync,
    ) -> Result<Option<PathBuf>> {
        let updating = self.0.updating.try_lock();
        let _updating = updating.map_err(|_| "an update is already running")?;
        let version = self.newer_version()?;
        if !self.can_update() {
            return Err("Sharelink cannot install updates here".into());
        }
        let file = if cfg!(target_os = "android") {
            "sharelink-android.apk"
        } else if cfg!(target_os = "macos") {
            "sharelink-app-macos.zip"
        } else if cfg!(windows) {
            "sharelink-app-windows.zip"
        } else {
            "sharelink-app-linux.tar.gz"
        };
        let source = Source::github();
        let folder = self.update_folder();
        // Android copies the file and unpacks its libraries. A computer keeps
        // the old and the new version for a while.
        let extra = 3;
        let get = download(&source, &folder, version, file, extra, &on_step);
        let path = tokio::select! {
            path = get => path?,
            () = self.0.cancel_update.notified() => return Ok(None),
        };
        if cfg!(target_os = "android") {
            return Ok(Some(path));
        }
        let place = Place::here().ok_or("Sharelink cannot install updates here")?;
        let size = std::fs::metadata(&path).map_err(text)?.len();
        // It can be on another disk than the download.
        source.check_space(place.parent(), size.saturating_mul(extra))?;
        on_step(UpdateStep::Checking);
        let archive = path.clone();
        let unpack = move || place.unpack(&archive, version);
        tokio::task::spawn_blocking(unpack).await.map_err(text)??;
        Ok(Some(path))
    }

    /// Stops the download. What arrived is kept for the next time.
    pub fn cancel_update(&self) {
        self.0.cancel_update.notify_waiters();
    }

    /// Starts to replace this app with what `get_update` has prepared. The app
    /// then has to close, and is started again. Not during a transfer.
    pub async fn begin_update(&self) -> Result<()> {
        let updating = self.0.updating.try_lock();
        let _updating = updating.map_err(|_| "an update is already running")?;
        if self.is_transferring() {
            return Err("files are being transferred".into());
        }
        let version = self.newer_version()?;
        let place = Place::here().ok_or("Sharelink cannot install updates here")?;
        let start = move || place.start_helper(version);
        tokio::task::spawn_blocking(start).await.map_err(text)?
    }

    /// Call it once the app has started and works. A new version is kept only
    /// then. Returns why the last update failed, once.
    pub fn started_well(&self) -> Option<String> {
        if self.newer_version().is_err() {
            // Of the version that runs now, or none.
            let _ = std::fs::remove_dir_all(self.update_folder());
        }
        Place::here()?.report_start(sharelink_net::VERSION)
    }

    fn newer_version(&self) -> Result<Version> {
        let state = lock(&self.0.store).update_state().map_err(text)?;
        state.newer().ok_or("there is no newer version".into())
    }

    fn update_folder(&self) -> PathBuf {
        lock(&self.0.store).folder().join("update")
    }

    /// Whether files are being sent or received, or a transfer that is not
    /// paused waits for its connection.
    fn is_transferring(&self) -> bool {
        let sends = !lock(&self.0.sending).is_empty();
        sends || lock(&self.0.accepted).values().any(|a| a.running)
    }

    /// Answers a question. A question that is gone is ignored.
    pub fn answer(&self, question: u32, yes: bool) {
        if let Some(answer) = lock(&self.0.questions).remove(&question) {
            let _ = answer.send(yes);
        }
    }

    /// The same name until pairing ends, so that it does not change on the
    /// other screen when the link is renewed.
    fn shown_name(&self) -> Result<String> {
        let mut shown = lock(&self.0.shown_name);
        if let Some(name) = &*shown {
            return Ok(name.clone());
        }
        let name = temporary_name().map_err(text)?;
        *shown = Some(name.clone());
        Ok(name)
    }

    /// Makes this device ready to pair, and returns what to show.
    pub fn begin_pairing(&self) -> Result<OwnInvite> {
        let node = &self.0.node;
        let invite = Invite::new(node.id(), node.addresses()).map_err(text)?;
        let name = self.shown_name()?;
        *lock(&self.0.invite) = Some(Arc::new(invite.open()));
        node.allow_pairing(true);
        node.announce(Some(&name));
        let link = invite.to_string();
        Ok(OwnInvite { link, name })
    }

    pub fn end_pairing(&self) {
        *lock(&self.0.invite) = None;
        *lock(&self.0.shown_name) = None;
        self.0.node.allow_pairing(false);
        self.0.node.announce(None);
    }

    /// Pairs using a link shown by the other device.
    pub async fn pair_with_link(&self, link: &str) -> Result<String> {
        let invite: Invite = link.parse().map_err(text)?;
        let conn = connect_to_pair(&self.0.node, invite.id, &invite.addrs).await?;
        let name = self.settings().name;
        let device = pair_by_link(&conn, self.id(), &name, &invite).await;
        self.paired(&conn, device.map_err(text)?)
    }

    /// Pairs with a nearby device. Asks the user to compare codes.
    pub async fn pair_nearby(&self, id: EndpointId) -> Result<String> {
        let addrs = self.known_addresses(id);
        let conn = connect_to_pair(&self.0.node, id, &addrs).await?;
        let (shown, real) = (self.shown_name()?, self.settings().name);
        let names = Names {
            shown: &shown,
            real: &real,
        };
        let confirm = |request| self.ask_to_pair(&conn, request);
        let device = pair_by_code(&conn, self.id(), names, confirm).await;
        self.paired(&conn, device.map_err(text)?)
    }

    /// Sends files and folders in the background. Returns the transfer number.
    /// Choosing the same files as a paused transfer continues that one.
    pub async fn send(&self, to: EndpointId, paths: Vec<PathBuf>) -> Result<u32> {
        let unsent = Unsent { to, paths };
        let same = lock(&self.0.unsent)
            .iter()
            .find(|(_, u)| **u == unsent)
            .map(|(number, _)| *number);
        let paused = same.filter(|n| lock(&self.0.paused_sends).contains_key(n));
        let transfer = paused.unwrap_or_else(|| self.number());
        let send = self.prepare(transfer, unsent.clone()).await?;
        lock(&self.0.paused_sends).remove(&transfer);
        self.remember_unsent(transfer, Some(unsent));
        self.start_sending(transfer, send);
        Ok(transfer)
    }

    /// The files and folders still needed for sending. On Android these are
    /// copies, and all others can be deleted.
    pub fn unsent_paths(&self) -> Vec<PathBuf> {
        let all = lock(&self.0.unsent);
        all.values().flat_map(|u| u.paths.clone()).collect()
    }

    /// Lists the files, which can take a while for a large folder.
    async fn prepare(&self, transfer: u32, unsent: Unsent) -> Result<PausedSend> {
        let Unsent { to, paths } = unsent;
        let device = self.devices()?.into_iter().find(|d| d.id == to);
        let device = device.ok_or("this device is not paired")?;
        let (files, skipped) = tokio::task::spawn_blocking(move || collect(&paths))
            .await
            .map_err(text)??;
        let total: u64 = files.iter().map(SourceFile::size).sum();
        let names = files.iter().map(SourceFile::name);
        let started = Event::Started {
            transfer,
            incoming: false,
            id: to,
            peer: device.name,
            label: label(names, files.len()),
            total,
            skipped,
        };
        Ok(PausedSend {
            to,
            transfer_id: transfer_id(self.id(), to, &files),
            files,
            started,
            paused_here: false,
        })
    }

    /// Shows what was still being sent when the app closed, as paused.
    async fn restore(self, all: BTreeMap<u32, Unsent>) {
        for (transfer, unsent) in all {
            let Ok(send) = self.prepare(transfer, unsent).await else {
                // The files or the pairing are gone.
                self.remember_unsent(transfer, None);
                continue;
            };
            let started = send.started.clone();
            lock(&self.0.paused_sends).insert(transfer, send);
            self.emit(started);
            self.emit(Event::Paused {
                transfer,
                reason: Some("the app was closed".into()),
                can_resume: true,
            });
        }
    }

    fn remember_unsent(&self, transfer: u32, unsent: Option<Unsent>) {
        let mut all = lock(&self.0.unsent);
        match unsent {
            Some(unsent) => drop(all.insert(transfer, unsent)),
            None if all.remove(&transfer).is_none() => return,
            None => {}
        }
        // If this fails, the user has to choose the files again after a restart.
        let _ = lock(&self.0.store).save_unsent(all.values());
    }

    fn start_sending(&self, transfer: u32, mut send: PausedSend) {
        self.emit(send.started.clone());
        let engine = self.clone();
        let pause = Arc::new(Notify::new());
        let paused_here = Arc::new(AtomicBool::new(false));
        let here = paused_here.clone();
        let key = (send.to, send.transfer_id);
        // Held until the task is registered, so that it cannot finish first.
        let mut sending = lock(&self.0.sending);
        let paused = pause.clone();
        let task = tokio::spawn(async move {
            let node = engine.0.node.clone();
            let (to, files) = (send.to, &send.files);
            let sizes = files.iter().map(SourceFile::size).collect();
            let (on_progress, latest) = engine.progress(transfer, sizes);
            let addrs = || engine.addresses_with(to, engine.typed_address(to));
            let news = |news: ConnectionNews| match news {
                ConnectionNews::Lost(_) => {
                    engine.show_latest(transfer, &latest);
                    let can_resume = false; // It tries by itself.
                    engine.emit(Event::Waiting {
                        transfer,
                        can_resume,
                    });
                }
                ConnectionNews::Runs(link) => engine.emit(Event::Link { transfer, link }),
                ConnectionNews::Met(about) => engine.met(to, &about),
            };
            let result = send_until_done(&node, to, addrs, files, on_progress, news, &paused).await;
            if matches!(result, Err(Error::Removed)) {
                engine.removed_by(to);
            }
            let stopped = matches!(result, Err(Error::Paused | Error::Connection(_)));
            {
                // Always in one of the two, so that a receiver that asks for it
                // is not told that it is gone.
                let mut sending = lock(&engine.0.sending);
                if sending.remove(&transfer).is_none() {
                    return; // Cancelled, which has been reported.
                }
                if stopped {
                    let paused = matches!(result, Err(Error::Paused));
                    send.paused_here = paused && here.load(Ordering::Relaxed);
                    lock(&engine.0.paused_sends).insert(transfer, send);
                }
            }
            if stopped {
                engine.show_latest(transfer, &latest);
            }
            engine.emit(match result {
                Ok(network) => Event::Finished {
                    transfer,
                    paths: Vec::new(),
                    network: Some(network),
                },
                Err(Error::Paused) => Event::Paused {
                    transfer,
                    reason: None,
                    can_resume: true,
                },
                // Tried for minutes. The user can continue once it is back.
                Err(Error::Connection(_)) => Event::Paused {
                    transfer,
                    reason: Some("the other device could not be reached".into()),
                    can_resume: true,
                },
                Err(e) => Event::Failed {
                    transfer,
                    message: e.to_string(),
                },
            });
        });
        let task = task.abort_handle();
        let outgoing = Outgoing {
            task,
            pause,
            key,
            paused_here,
        };
        sending.insert(transfer, outgoing);
    }

    /// Pauses a transfer in either direction. The other device is told, and
    /// both keep what they have.
    pub fn pause(&self, transfer: u32) {
        if let Some(outgoing) = lock(&self.0.sending).get(&transfer) {
            outgoing.paused_here.store(true, Ordering::Relaxed);
            // The task reports it once the other device has been told.
            return outgoing.pause.notify_one();
        }
        let mut accepted = lock(&self.0.accepted);
        let found = accepted.values_mut().find(|a| a.number == transfer);
        if let Some(accepted) = found.filter(|a| !a.paused) {
            accepted.paused = true;
            // Reported when receiving stops.
            accepted.pause.notify_one();
        }
    }

    /// Continues a paused transfer. A receiver asks the sender to, and tries
    /// again until it is there.
    pub fn resume(&self, transfer: u32) -> Result<()> {
        let send = lock(&self.0.paused_sends).remove(&transfer);
        if let Some(send) = send {
            self.start_sending(transfer, send);
            return Ok(());
        }
        let mut accepted = lock(&self.0.accepted);
        let mut all = accepted.iter_mut();
        let found = all.find(|(_, a)| a.number == transfer && !a.running);
        let (key, entry) = found.ok_or("this transfer is not paused")?;
        if !entry.can_continue {
            return Err("only the sending device can continue this transfer".into());
        }
        let task = tokio::spawn(self.clone().ask_sender(*key, transfer));
        entry.asking = Some(Asking(task.abort_handle()));
        let can_resume = false; // It is being done.
        self.emit(Event::Waiting {
            transfer,
            can_resume,
        });
        Ok(())
    }

    /// Ends when the transfer continues or is cancelled, or if the sender says
    /// that it will not continue.
    async fn ask_sender(self, key: TransferKey, transfer: u32) {
        let (sender, transfer_id) = key;
        let node = &self.0.node;
        let mut wait = Duration::from_secs(1);
        while !node.is_closed() {
            let ask = async {
                let typed = self.typed_address(sender);
                let addrs = self.addresses_with(sender, typed).await;
                let conn = node.connect(sender, &addrs).await?;
                ask_to_continue(&conn, transfer_id).await
            };
            let answer = tokio::time::timeout(CONNECT_TIMEOUT, ask).await;
            let name = self.name_of(sender);
            let (reason, can_resume) = match answer {
                Ok(Ok(Continues::PausedThere)) => (format!("Paused on {name}"), true),
                Ok(Ok(Continues::Gone)) => {
                    let reason = format!("{name} no longer has it. Send it again on {name}");
                    (reason, false)
                }
                Ok(Err(Error::Removed)) => {
                    self.removed_by(sender);
                    let reason = format!("{name} removed this device. Pair them again");
                    (reason, false)
                }
                // Also after a yes: if it does not come, it is asked again.
                _ => {
                    tokio::select! {
                        () = tokio::time::sleep(wait) => {}
                        () = node.wait_for(sender) => {}
                    }
                    wait = (wait * 2).min(LONGEST_WAIT);
                    continue;
                }
            };
            let mut accepted = lock(&self.0.accepted);
            if let Some(entry) = accepted.get_mut(&key).filter(|a| !a.running) {
                self.emit(Event::Paused {
                    transfer,
                    reason: Some(reason),
                    can_resume,
                });
                entry.asking = None;
            }
            return;
        }
    }

    /// A paired device asks this one to continue sending to it. Nothing else can
    /// be asked for. `None` if it is too early to tell.
    fn asked(&self, by: EndpointId, transfer_id: [u8; 16]) -> Option<Continues> {
        let key = (by, transfer_id);
        let sending = lock(&self.0.sending);
        if sending.values().any(|o| o.key == key) {
            return Some(Continues::Yes);
        }
        let mut paused = lock(&self.0.paused_sends);
        let mut all = paused.iter();
        let found = all.find(|(_, p)| (p.to, p.transfer_id) == key);
        let Some((number, here)) = found.map(|(n, p)| (*n, p.paused_here)) else {
            // After a start, the files are looked up again first.
            let unknown = |n: &u32| !paused.contains_key(n) && !sending.contains_key(n);
            let unsent = lock(&self.0.unsent);
            let early = unsent.iter().any(|(n, u)| u.to == by && unknown(n));
            return (!early).then_some(Continues::Gone);
        };
        if here {
            return Some(Continues::PausedThere);
        }
        let send = paused.remove(&number)?;
        drop((paused, sending));
        self.start_sending(number, send);
        Some(Continues::Yes)
    }

    /// Cancels a transfer in either direction. The other device is told,
    /// unless the transfer was paused, which ended the connection.
    pub fn cancel(&self, transfer: u32) {
        let mut found = lock(&self.0.paused_sends).remove(&transfer).is_some();
        if let Some(outgoing) = lock(&self.0.sending).remove(&transfer) {
            outgoing.task.abort();
            found = true;
        }
        lock(&self.0.accepted).retain(|_, accepted| {
            if accepted.number == transfer {
                cancel(&accepted.conn);
                found = true;
            }
            accepted.number != transfer
        });
        if found {
            let message = "cancelled".into();
            self.emit(Event::Failed { transfer, message });
        }
    }

    fn saw(&self, present: Vec<EndpointId>) {
        let mut seen = lock(&self.0.seen);
        if present.is_empty() && seen.present.is_empty() {
            return;
        }
        seen.update(present, unix_now());
        // Only a hint, so nothing is lost if this fails.
        let _ = lock(&self.0.store).save_last_seen(&seen.last);
    }

    /// When each device was last on this network, in seconds since 1970. Kept
    /// when the app closes. If the system ends the app without notice, the
    /// time may be that of the last change.
    pub fn last_seen(&self) -> HashMap<EndpointId, u64> {
        lock(&self.0.seen).last.clone()
    }

    /// Looks for devices on this network at once. Call it when the app was not
    /// able to listen for a while, as on a phone that showed another app.
    pub fn refresh(&self) {
        self.0.node.refresh();
    }

    /// To find out why a device is not seen. Only for the screen.
    pub async fn diagnostics(&self) -> Diagnostics {
        self.0.node.diagnostics().await
    }

    /// Closes all connections. Unfinished transfers can be resumed later.
    pub async fn stop(&self) {
        let present = lock(&self.0.seen).present.clone();
        self.saw(present);
        self.0.node.close().await;
    }

    pub fn is_stopped(&self) -> bool {
        self.0.node.is_closed()
    }

    /// Transfers that have ended, newest first.
    pub fn history(&self) -> Result<Vec<HistoryEntry>> {
        let mut entries = lock(&self.0.store).history().map_err(text)?;
        entries.reverse();
        Ok(entries)
    }

    pub fn clear_history(&self) -> Result<()> {
        lock(&self.0.store).clear_history().map_err(text)
    }

    /// Writes a transfer to the history once it has ended.
    fn record(&self, event: &Event) {
        let (transfer, error, path) = match event {
            Event::Started {
                transfer,
                incoming,
                id,
                peer,
                label,
                total,
                ..
            } => {
                let entry = HistoryEntry {
                    time: 0,
                    incoming: *incoming,
                    error: None,
                    total: *total,
                    peer: peer.clone(),
                    label: label.clone(),
                    peer_id: id.to_string(),
                    path: None,
                };
                lock(&self.0.unfinished).insert(*transfer, entry);
                return;
            }
            Event::Finished {
                transfer, paths, ..
            } => (transfer, None, paths.first().cloned()),
            Event::Failed { transfer, message } => (transfer, Some(message.clone()), None),
            _ => return,
        };
        self.remember_unsent(*transfer, None);
        let entry = lock(&self.0.unfinished).remove(transfer);
        if let Some(entry) = entry {
            let time = unix_now();
            // The transfer itself is not affected if this fails.
            let _ = lock(&self.0.store).add_history(HistoryEntry {
                time,
                error,
                path,
                ..entry
            });
        }
    }

    fn emit(&self, event: Event) {
        self.record(&event);
        // Fails only when the app is closing.
        let _ = self.0.events.send(event);
    }

    /// The name of a paired device, for a text on the screen.
    fn name_of(&self, id: EndpointId) -> String {
        let devices = self.devices().unwrap_or_default();
        let found = devices.into_iter().find(|d| d.id == id);
        found.map_or_else(|| "the other device".into(), |d| d.name)
    }

    fn number(&self) -> u32 {
        self.0.next_number.fetch_add(1, Ordering::Relaxed)
    }

    /// Those where the device was during this run of the app.
    fn known_addresses(&self, id: EndpointId) -> Vec<SocketAddr> {
        let used = lock(&self.0.addresses).get(&id).cloned();
        used.unwrap_or_default()
    }

    /// The address that the user typed in, if it may be used.
    fn typed_address(&self, id: EndpointId) -> Option<SocketAddr> {
        let on = self.settings().lan_access;
        on.then(|| self.saved_address(id)).flatten()
    }

    /// Where a phone would be whose hotspot this computer uses, since hotspots
    /// often hide devices from each other. Empty unless connecting by address
    /// is on: whoever runs the network learns the ID that is asked for.
    async fn hotspot_addresses(&self) -> Vec<SocketAddr> {
        if !self.settings().lan_access || cfg!(target_os = "android") {
            return Vec::new();
        }
        let replaced = lock(&self.0.gateways).clone();
        let all = match replaced {
            Some(all) => all,
            None => {
                let on_port = |ip| SocketAddr::new(ip, LAN_PORT);
                gateways().await.into_iter().map(on_port).collect()
            }
        };
        // A gateway on the internet is never one of our phones. Several come
        // from cables and VPNs, and each attempt takes time.
        all.into_iter()
            .filter(|a| is_private(a.ip()))
            .take(3)
            .collect()
    }

    /// Replaces what the system says, for tests.
    #[doc(hidden)]
    pub fn set_gateways(&self, all: Vec<SocketAddr>) {
        *lock(&self.0.gateways) = Some(all);
    }

    /// The known addresses, and the typed one or that of a hotspot's phone, if
    /// the device is there now. They are not needed while the device is found in
    /// the normal way.
    async fn addresses_with(&self, id: EndpointId, typed: Option<SocketAddr>) -> Vec<SocketAddr> {
        let mut all = self.known_addresses(id);
        if lock(&self.0.seen).present.contains(&id) {
            return all;
        }
        let mut doubtful = self.hotspot_addresses().await;
        doubtful.extend(typed);
        doubtful.sort_unstable();
        doubtful.dedup();
        doubtful.retain(|addr| !all.contains(addr));
        // At the same time, since each one that is silent takes 3 seconds.
        let mut asked = JoinSet::new();
        for addr in doubtful {
            asked.spawn(async move { answers_at(id, addr).await.then_some(addr) });
        }
        while let Some(answer) = asked.join_next().await {
            all.extend(answer.ok().flatten());
        }
        all
    }

    fn remember(&self, conn: &Connection) {
        for addr in peer_addresses(conn) {
            self.add_address(conn.remote_id(), addr);
        }
    }

    fn paired(&self, conn: &Connection, device: PairedDevice) -> Result<String> {
        let id = device.id;
        let name = self.save_paired(conn, device)?;
        let shown = name.clone();
        self.emit(Event::Paired { id, name: shown });
        Ok(name)
    }

    /// Returns the name of the device. The caller announces it.
    fn save_paired(&self, conn: &Connection, device: PairedDevice) -> Result<String> {
        let name = device.name.clone();
        self.remember(conn);
        lock(&self.0.store).add(device).map_err(text)?;
        self.0.node.set_paired(&self.devices()?);
        Ok(name)
    }

    /// Shows a question, and waits for the answer or for the other device to
    /// go away.
    async fn ask(&self, conn: &Connection, event: impl FnOnce(u32) -> Event) -> bool {
        let question = self.number();
        let (tx, rx) = oneshot::channel();
        lock(&self.0.questions).insert(question, tx);
        // Also runs if the caller gives up waiting.
        let _closed = CloseQuestion(self, question);
        self.emit(event(question));
        tokio::select! {
            answer = rx => answer.unwrap_or(false),
            _ = conn.closed() => false,
        }
    }

    async fn ask_to_pair(&self, conn: &Connection, request: PairRequest) -> bool {
        self.ask(conn, |question| Event::PairQuestion {
            question,
            name: request.device.name,
            code: request.code,
        })
        .await
    }

    /// Cleans the receive folder at start and then once a day, for apps that
    /// stay open.
    async fn remove_old_daily(self) {
        while !self.0.node.is_closed() {
            let folder = self.settings().folder;
            let removed = tokio::task::spawn_blocking(move || remove_old_transfers(&folder)).await;
            if let Ok(removed) = removed
                && removed != Removed::default()
            {
                self.emit(Event::RemovedOld {
                    files: u32::try_from(removed.files).unwrap_or(u32::MAX),
                    bytes: removed.bytes,
                });
            }
            tokio::time::sleep(CLEANUP_INTERVAL).await;
        }
    }

    async fn accept_all(self) {
        // Limits what strangers on the network can make us do at once.
        let handshakes = Arc::new(Semaphore::new(32));
        while let Some(attempt) = self.0.node.accept().await {
            let Ok(permit) = handshakes.clone().try_acquire_owned() else {
                continue;
            };
            let engine = self.clone();
            tokio::spawn(async move {
                let Some(inbound) = engine.handshake(attempt).await else {
                    return;
                };
                drop(permit);
                match inbound {
                    Inbound::Pairing(conn) => engine.answer_pairing(conn).await,
                    Inbound::Transfer(conn) => engine.receive(conn).await,
                }
            });
        }
    }

    async fn handshake(&self, attempt: Attempt) -> Option<Inbound> {
        let result = tokio::time::timeout(HANDSHAKE_TIMEOUT, attempt.finish());
        result.await.ok()?.ok()
    }

    async fn answer_pairing(&self, conn: Connection) {
        let invite = lock(&self.0.invite).clone();
        let (Some(invite), Ok(_one)) = (invite, self.0.pairing.try_lock()) else {
            return refuse_unpaired(&conn);
        };
        let Ok(shown) = self.shown_name() else {
            return refuse_unpaired(&conn);
        };
        let real = self.settings().name;
        let names = Names {
            shown: &shown,
            real: &real,
        };
        let confirm = |request| self.ask_to_pair(&conn, request);
        let result = answer_pairing(&conn, self.id(), names, Some(&invite), confirm).await;
        let result = result
            .map_err(text)
            .and_then(|d| Ok((d.id, self.save_paired(&conn, d)?)));
        match result {
            Ok((id, name)) => {
                // First, since the app may open the next session at once.
                self.end_pairing();
                self.emit(Event::Paired { id, name });
            }
            Err(message) => self.emit(Event::PairingFailed { message }),
        }
    }

    async fn receive(&self, conn: Connection) {
        let id = conn.remote_id();
        let Ok(devices) = self.devices() else {
            return; // Not refused, which would tell it that it was removed.
        };
        let Some(device) = devices.into_iter().find(|d| d.id == id) else {
            return refuse_unpaired(&conn);
        };
        self.remember(&conn);

        // Set once the user accepts: the key, number and attempt.
        let current: Mutex<Option<(TransferKey, u32, u32)>> = Mutex::new(None);
        let shown: Arc<Mutex<Option<Shown>>> = Arc::default();
        let pause = Arc::new(Notify::new());
        let decide = async |offer: IncomingOffer| {
            let key = (id, offer.transfer_id);
            self.met(id, &offer.about);
            let name = offer.about.name.clone().unwrap_or(device.name);
            // A transfer that was accepted before resumes without asking.
            let known = lock(&self.0.accepted).contains_key(&key);
            if !known && !self.ask_to_receive(&conn, &name, &offer).await {
                return false;
            }
            let (number, attempt) = self.accept(key, &conn, &pause, offer.can_continue);
            *lock(&current) = Some((key, number, attempt));
            let all = offer.files.iter().map(|(_, size)| *size).collect();
            *lock(&shown) = Some(self.progress(number, all));
            self.emit(Event::Started {
                transfer: number,
                incoming: true,
                id,
                peer: name,
                label: label(
                    offer.files.iter().map(|(n, _)| n.as_str()),
                    offer.files.len(),
                ),
                total: offer.total_size,
                skipped: 0,
            });
            true
        };
        let on_progress: OnProgress = {
            let shown = shown.clone();
            Arc::new(move |p| {
                let report = lock(&shown).clone();
                if let Some((report, _)) = report {
                    report(p);
                }
            })
        };
        let folder = self.settings().folder;
        let on_link = |link| {
            // Before the user accepts, there is no transfer to show it for.
            let transfer = lock(&current).map(|(_, transfer, _)| transfer);
            if let Some(transfer) = transfer {
                self.emit(Event::Link { transfer, link });
            }
        };
        let result = tokio::select! {
            result = receive_or_pause(&conn, &self.0.node, &folder, decide, on_progress, &pause) => {
                result
            }
            never = watch_link(&conn, on_link) => match never {},
        };

        if matches!(result, Err(Error::Removed)) {
            self.removed_by(id);
        }
        if let Err(Error::Asked(transfer_id)) = result {
            // Without an answer, it asks again.
            if let Some(answer) = self.asked(id, transfer_id) {
                answer_asked(&conn, answer);
            }
            return;
        }
        let Some((key, transfer, attempt)) = *lock(&current) else {
            return; // Never accepted.
        };
        let sender = self.name_of(id);
        let mut accepted = lock(&self.0.accepted);
        let Some(entry) = accepted.get_mut(&key).filter(|a| a.attempt == attempt) else {
            return; // Cancelled here, or replaced by a newer connection.
        };
        if matches!(result, Err(Error::Paused | Error::Connection(_)))
            && let Some((_, latest)) = &*lock(&shown)
        {
            self.show_latest(transfer, latest);
        }
        entry.running = false;
        let can_resume = entry.can_continue;
        // Kept, so that the transfer continues without asking when sent again.
        if (entry.paused && result.is_err()) || matches!(result, Err(Error::Paused)) {
            let there = !entry.paused;
            entry.paused = true;
            return self.emit(Event::Paused {
                transfer,
                reason: there.then(|| format!("Paused on {sender}")),
                can_resume,
            });
        }
        if matches!(result, Err(Error::Connection(_))) {
            return self.emit(Event::Waiting {
                transfer,
                can_resume,
            });
        }
        accepted.remove(&key);
        // Writing the history must not hold up other transfers.
        drop(accepted);
        self.emit(match result {
            Ok(paths) => Event::Finished {
                transfer,
                paths,
                network: None,
            },
            Err(e) => Event::Failed {
                transfer,
                message: e.to_string(),
            },
        });
    }

    async fn ask_to_receive(&self, conn: &Connection, from: &str, offer: &IncomingOffer) -> bool {
        let names = offer.files.iter().take(NAMES_SHOWN);
        self.ask(conn, |question| Event::OfferQuestion {
            question,
            from: from.into(),
            names: names.map(|(name, _)| printable(name)).collect(),
            file_count: offer.files.len() as u32,
            total: offer.total_size,
        })
        .await
    }

    fn accept(
        &self,
        key: TransferKey,
        conn: &Connection,
        pause: &Arc<Notify>,
        can_continue: bool,
    ) -> (u32, u32) {
        let mut accepted = lock(&self.0.accepted);
        let entry = accepted.entry(key).or_insert_with(|| Accepted {
            number: self.number(),
            attempt: 0,
            conn: conn.clone(),
            pause: pause.clone(),
            paused: false,
            running: true,
            can_continue,
            asking: None,
        });
        entry.attempt += 1;
        entry.conn = conn.clone();
        entry.pause = pause.clone();
        // The sender continued it.
        entry.paused = false;
        entry.running = true;
        entry.can_continue = can_continue;
        entry.asking = None;
        (entry.number, entry.attempt)
    }

    /// Progress is shown only now and then. Before a transfer stops, this shows
    /// the last number, so that both devices show the same.
    fn show_latest(&self, transfer: u32, latest: &AtomicU64) {
        let done = latest.load(Ordering::Relaxed);
        if done > 0 {
            self.emit(Event::Progress { transfer, done });
        }
    }

    /// Turns progress per file into progress for the whole transfer, at a rate
    /// a screen can show. Also returns the latest number, shown or not.
    fn progress(&self, transfer: u32, sizes: Vec<u64>) -> Shown {
        let mut before = Vec::with_capacity(sizes.len());
        let mut total = 0;
        for size in sizes {
            before.push(total);
            total += size;
        }
        let engine = self.clone();
        let last: Mutex<Option<Instant>> = Mutex::new(None);
        let latest = Arc::new(AtomicU64::new(0));
        let newest = latest.clone();
        let report: OnProgress = Arc::new(move |p| {
            let mut last = lock(&last);
            let done = before.get(p.file_index as usize).unwrap_or(&0) + p.file_done;
            newest.store(done, Ordering::Relaxed);
            if done == total || last.is_none_or(|t| t.elapsed() >= PROGRESS_INTERVAL) {
                *last = Some(Instant::now());
                engine.emit(Event::Progress { transfer, done });
            }
        });
        (report, latest)
    }
}

struct CloseQuestion<'a>(&'a Engine, u32);

impl Drop for CloseQuestion<'_> {
    fn drop(&mut self) {
        lock(&self.0.0.questions).remove(&self.1);
        self.0.emit(Event::QuestionClosed { question: self.1 });
    }
}

fn collect(paths: &[PathBuf]) -> Result<(Vec<SourceFile>, u32)> {
    let (mut files, mut skipped) = (Vec::new(), 0);
    for path in paths {
        let (found, left_out) =
            SourceFile::collect(path).map_err(|e| format!("{}: {e}", display_name(path)))?;
        files.extend(found);
        skipped += left_out.len() as u32;
    }
    if files.is_empty() {
        return Err("there are no files to send".into());
    }
    Ok((files, skipped))
}

fn display_name(path: &Path) -> String {
    path.file_name()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned()
}

fn label<'a>(mut names: impl Iterator<Item = &'a str>, count: usize) -> String {
    match (names.next(), count) {
        (Some(name), 1) => printable(name),
        _ => format!("{count} files"),
    }
}

/// A peer chooses file names, so control and direction characters are removed
/// before they are shown. They could make `exe.jpg` out of `gpj.exe`.
fn printable(name: &str) -> String {
    let direction = |c| matches!(c, '\u{200e}' | '\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}');
    let clean = |c: char| {
        if c.is_control() || direction(c) {
            '\u{fffd}'
        } else {
            c
        }
    };
    name.chars().map(clean).collect()
}

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

fn unix_now() -> u64 {
    let now = SystemTime::now().duration_since(UNIX_EPOCH);
    now.unwrap_or_default().as_secs()
}

fn text(e: impl ToString) -> String {
    e.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::thread::sleep;

    #[test]
    fn a_device_was_last_seen_when_it_left() {
        let [a, b] = [(); 2].map(|()| SecretKey::generate().public());
        let mut seen = Seen::default();
        seen.update(vec![a], 10);
        seen.update(vec![a, b], 20);
        seen.update(vec![b], 30);
        seen.update(vec![b], 40);
        assert_eq!(seen.last, HashMap::from([(a, 30), (b, 40)]));
    }

    struct TempDir(PathBuf);

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    async fn start(folder: &Path) -> (Engine, UnboundedReceiver<Event>) {
        let store = Store::open(folder).unwrap();
        let key = store.key().unwrap();
        Engine::start(store, key, false).await.unwrap()
    }

    /// Otherwise, a pairing screen that opens as soon as it hears of the new
    /// device gets the old temporary name, and is then closed.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn the_pairing_session_is_closed_before_the_new_device_is_announced() {
        let name = format!("sharelink-pairing-order-{}", std::process::id());
        let dir = TempDir(std::env::temp_dir().join(name));
        let (a, _a_events) = start(&dir.0.join("a")).await;
        let (b, mut events) = start(&dir.0.join("b")).await;

        let mut invite: Invite = b.begin_pairing().unwrap().link.parse().unwrap();
        let sockets = b.sockets();
        let port = sockets.iter().find(|s| s.is_ipv4()).unwrap().port();
        invite.addrs = vec![SocketAddr::from(([127, 0, 0, 1], port))];
        let link = invite.to_string();
        let join = tokio::spawn(async move { a.pair_with_link(&link).await });
        let limit = Duration::from_secs(30);
        let question = async {
            loop {
                if let Event::PairQuestion { question, .. } = events.recv().await.unwrap() {
                    return question;
                }
            }
        };
        let question = tokio::time::timeout(limit, question).await.unwrap();

        // The session cannot close while this is locked.
        let session = lock(&b.0.invite);
        b.answer(question, true);
        let start = Instant::now();
        while b.devices().unwrap().is_empty() {
            assert!(start.elapsed() < limit, "the device was not saved");
            sleep(Duration::from_millis(5));
        }
        // Far longer than it takes to announce a device that was saved.
        sleep(Duration::from_millis(300));
        while let Ok(event) = events.try_recv() {
            assert!(!matches!(event, Event::Paired { .. }), "announced too soon");
        }
        drop(session);

        let paired =
            async { while !matches!(events.recv().await.unwrap(), Event::Paired { .. }) {} };
        tokio::time::timeout(limit, paired).await.unwrap();
        assert!(lock(&b.0.invite).is_none());
        assert!(lock(&b.0.shown_name).is_none());
        join.await.unwrap().unwrap();
    }
}
