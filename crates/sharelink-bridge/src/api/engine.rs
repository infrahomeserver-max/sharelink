//! The interface the app uses. Device IDs are passed as text.

use crate::frb_generated::StreamSink;
use crate::running;
use crate::sealer::AppSealer;
use flutter_rust_bridge::{DartFnFuture, frb};
use sharelink_core::{Engine, Event, HistoryEntry, Scanned, Settings, Store, UpdateStep};
use sharelink_net::{LAN_PORT, Platform};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};
use tokio::runtime::Handle;
use tokio::sync::mpsc::UnboundedReceiver;

/// The system a device runs. Dart has a `Platform` of its own.
pub enum DeviceSystem {
    Linux,
    Windows,
    MacOs,
    Android,
}

#[frb] // Needed for the one below.
pub struct Device {
    pub id: String,
    pub name: String,
    /// Not known until the first transfer, or with an older version.
    pub system: Option<DeviceSystem>,
    /// The version of Sharelink on it, as it was at the last transfer.
    pub version: Option<String>,
    /// It has removed this device, so both must pair again.
    #[frb(default = false)]
    pub removed_us: bool,
}

pub struct LastSeen {
    pub id: String,
    /// In seconds since 1970.
    pub time: i64,
}

/// A network interface that is used to find devices.
pub struct NetworkInterface {
    pub name: String,
    pub addresses: Vec<String>,
    /// Why this device cannot listen there. Empty if it can.
    pub problem: String,
}

/// What the search for devices does at the moment. Only for the screen: the
/// addresses must not be logged.
pub struct Diagnostics {
    /// Why nothing can be found at all. Empty if there is no reason.
    pub problem: String,
    pub interfaces: Vec<NetworkInterface>,
    /// Records of other devices that are known now, also of strangers.
    pub records: u32,
    /// When a new or changed record was last heard, in seconds since 1970.
    pub last_record: Option<i64>,
    /// When this device last announced itself, in seconds since 1970.
    pub last_announcement: Option<i64>,
}

/// What the pairing screen shows about this device.
pub struct OwnInvite {
    pub link: String,
    /// Temporary name that others see in their list of nearby devices.
    pub name: String,
}

pub struct AppSettings {
    /// Name other devices see once paired.
    pub name: String,
    /// Where received files go.
    pub folder: String,
    pub reduce_animations: bool,
    /// Connect to paired devices by address too. The fixed port that this needs
    /// is used from the next start on.
    pub lan_access: bool,
    pub appearance: Appearance,
    pub transfer_view: TransferView,
}

/// How transfers are listed.
pub enum TransferView {
    Cards,
    Table,
}

/// Whether the app is light or dark.
pub enum Appearance {
    /// Like the rest of the system.
    System,
    Light,
    Dark,
}

/// How other devices can reach this one by address.
pub struct LanInfo {
    /// The fixed port is in use.
    pub active: bool,
    pub port: u16,
    /// Why it is not, although it should be. Empty if all is well.
    pub problem: String,
    /// With the port. Empty unless active.
    pub addresses: Vec<String>,
}

/// What is known about newer versions.
#[frb] // Needed for the ones below.
pub struct Updates {
    /// Check once a day, when the app starts.
    pub automatic: bool,
    /// The user has answered the notice about the automatic check. Nothing is
    /// checked automatically before that.
    pub told: bool,
    /// A version that is newer than this one, such as `0.1.4`. Empty if none
    /// is known.
    pub newer: String,
    /// Where the user can download it. Empty if none is known.
    pub page: String,
    /// Whether this app can install it.
    #[frb(default = false)]
    pub can_install: bool,
    /// Installs the newest version from a terminal. Empty on Android.
    #[frb(default = "")]
    pub install_command: String,
}

pub enum UpdateStage {
    /// `done` of `total` bytes are there.
    Download,
    /// The connection was lost, and is tried again.
    Waiting,
    /// It is compared with its checksum and unpacked.
    Checking,
    /// The last one. On Android, `text` is the file to install. On a computer,
    /// `begin_update` comes next.
    Ready,
    /// The last one. `text` says why.
    Failed,
    /// The last one.
    Cancelled,
}

/// How the download of an update runs.
pub struct UpdateProgress {
    pub stage: UpdateStage,
    pub done: i64,
    pub total: i64,
    pub text: String,
}

/// What a picture from the camera shows.
pub struct ScannedCode {
    /// There is a QR code in it, maybe not one of Sharelink.
    pub found: bool,
    /// For `pair_with_link`. Empty if there is none.
    pub link: String,
}

/// A transfer that has ended.
pub struct HistoryItem {
    /// When it ended, in seconds since 1970.
    pub time: i64,
    pub incoming: bool,
    /// Why it stopped. Empty if everything arrived.
    pub error: String,
    pub total: i64,
    pub peer: String,
    /// Empty in old entries.
    pub peer_id: String,
    pub label: String,
    /// Where the first received file was saved. Empty if not known.
    pub path: String,
}

/// What this device uses to reach another one.
pub enum Medium {
    Wifi,
    Cable,
    /// Something else, or not certain.
    Unknown,
}

/// How another device is reached. Only for the screen: the address must not be
/// logged.
pub struct Link {
    pub medium: Medium,
    /// Empty if there is no connection yet.
    pub address: String,
    pub round_trip_ms: f64,
    /// The shortest one seen on this connection.
    pub shortest_round_trip_ms: f64,
    /// Counts only what this device sent.
    pub lost_percent: f64,
    /// 0 if not known yet.
    pub bytes_per_second: i64,
    pub limit: Limit,
}

/// What holds a transfer up, seen from this device.
pub enum Limit {
    ThisDevice,
    OtherDevice,
    Network,
    /// A receiver cannot tell these two apart.
    NetworkOrOther,
    Unclear,
}

pub enum EventKind {
    Nearby,
    /// `items` has the IDs of the paired devices on this network, and `links`
    /// how each of them is reached.
    Reachable,
    /// `links` has how the connection of a transfer runs. Sent about once a
    /// second.
    Link,
    PairQuestion,
    OfferQuestion,
    QuestionClosed,
    Paired,
    PairingFailed,
    /// Ask for `devices` again.
    DevicesChanged,
    Started,
    Progress,
    Waiting,
    Paused,
    Finished,
    Failed,
    /// Partly received files older than 7 days were deleted: `count` files
    /// and `bytes`.
    RemovedOld,
}

/// `sharelink_core::Event` as one flat type, which keeps the generated Dart
/// code free of further packages. Fields that a kind does not use are empty.
pub struct AppEvent {
    pub kind: EventKind,
    /// Number of the question or transfer.
    pub number: u32,
    /// Name of the other device.
    pub peer: String,
    /// Pairing code, transfer label, error message, reason for a pause, or how
    /// the network did during a transfer that was sent.
    pub text: String,
    /// File names of an offer, paths of received files, or device IDs. For a
    /// transfer that starts and a new pairing, the ID of the other device.
    pub items: Vec<String>,
    pub links: Vec<Link>,
    /// Files in an offer, or files that were skipped when sending.
    pub count: u32,
    /// Total size, or bytes done.
    pub bytes: i64,
    pub incoming: bool,
    /// For a transfer that is paused or waits: whether `resume` can help.
    pub can_resume: bool,
    pub devices: Vec<Device>,
}

/// Why the app could not start.
pub struct StartError {
    pub message: String,
    /// There is a key, but it cannot be used. If trying again does not help,
    /// only `AppEngine::start_over` does.
    pub key_unreadable: bool,
}

impl From<String> for StartError {
    fn from(message: String) -> Self {
        Self {
            message,
            key_unreadable: false,
        }
    }
}

#[frb(opaque)]
pub struct AppEngine {
    engine: Engine,
    events: Mutex<Option<UnboundedReceiver<Event>>>,
}

impl AppEngine {
    /// `data_folder` holds the key, settings and paired devices. Without one,
    /// the usual place for this user is used.
    pub async fn start(data_folder: Option<String>) -> Result<AppEngine, StartError> {
        Self::start_with(open_store(data_folder)?).await
    }

    /// For Android, where only the app can reach the system's encryption.
    /// `seal` encrypts the key and `open` decrypts it. Both return an empty
    /// list if that fails.
    pub async fn start_sealed(
        data_folder: String,
        seal: impl Fn(Vec<u8>) -> DartFnFuture<Vec<u8>> + Send + Sync + 'static,
        open: impl Fn(Vec<u8>) -> DartFnFuture<Vec<u8>> + Send + Sync + 'static,
    ) -> Result<AppEngine, StartError> {
        let sealer = AppSealer::new(Handle::current(), Box::new(seal), Box::new(open));
        let store = open_store(Some(data_folder))?.with_sealer(Arc::new(sealer));
        Self::start_with(store).await
    }

    /// Deletes the key, the paired devices and what was being sent to them, so
    /// that the next start creates a new identity. No engine may be running.
    pub async fn start_over(data_folder: Option<String>) -> Result<(), String> {
        let store = open_store(data_folder).map_err(|e| e.message)?;
        store.start_over().map_err(|e| e.to_string())
    }

    #[frb(ignore)]
    async fn start_with(store: Store) -> Result<Self, StartError> {
        let (engine, events) = running::start(store, true).await?;
        let events = Mutex::new(Some(events));
        Ok(Self { engine, events })
    }

    /// Delivers all events. Can be used once.
    pub async fn events(&self, sink: StreamSink<AppEvent>) {
        let events = self.events.lock().ok().and_then(|mut e| e.take());
        let Some(mut events) = events else { return };
        while let Some(event) = events.recv().await {
            if sink.add(convert(event)).is_err() {
                return;
            }
        }
    }

    #[frb(sync)]
    pub fn id(&self) -> String {
        self.engine.id().to_string()
    }

    /// For example `0.1.1 (build 1234567)`.
    #[frb(sync)]
    pub fn version(&self) -> String {
        sharelink_net::VERSION_TEXT.into()
    }

    /// Opens one of the project's own pages in the browser. Not for Android.
    pub async fn open_page(&self, url: String) -> Result<(), String> {
        sharelink_core::open_page(&url).map_err(|e| e.to_string())
    }

    /// Asks nobody.
    #[frb(sync)]
    pub fn updates(&self) -> Result<Updates, String> {
        self.engine.updates().map(|u| self.updates_shown(u))
    }

    /// False except in a build for the update test in CI, where nobody can tap.
    #[frb(sync)]
    pub fn is_update_test(&self) -> bool {
        self.engine.is_update_test()
    }

    /// Downloads and checks the newer version. Only after the user has asked for
    /// it.
    pub async fn get_update(&self, sink: StreamSink<UpdateProgress>) {
        let send = |stage, done: u64, total: u64, text: String| {
            // If nobody listens any more, there is nobody to tell.
            let _ = sink.add(UpdateProgress {
                stage,
                done: i64::try_from(done).unwrap_or(i64::MAX),
                total: i64::try_from(total).unwrap_or(i64::MAX),
                text,
            });
        };
        let percent = Mutex::new(None);
        let on_step = |step| match step {
            UpdateStep::Download { done, total } => {
                // Not for each of the thousands of small parts.
                let now = Some(done * 100 / total.max(1));
                let before = percent.lock().map(|mut p| std::mem::replace(&mut *p, now));
                if before.is_ok_and(|before| before != now) {
                    send(UpdateStage::Download, done, total, String::new());
                }
            }
            UpdateStep::Waiting => {
                if let Ok(mut percent) = percent.lock() {
                    *percent = None;
                }
                send(UpdateStage::Waiting, 0, 0, String::new());
            }
            UpdateStep::Checking => send(UpdateStage::Checking, 0, 0, String::new()),
        };
        let (stage, text) = match self.engine.get_update(on_step).await {
            Ok(Some(path)) => (UpdateStage::Ready, path.display().to_string()),
            Ok(None) => (UpdateStage::Cancelled, String::new()),
            Err(why) => (UpdateStage::Failed, why),
        };
        send(stage, 0, 0, text);
    }

    /// Stops the download. What arrived is kept for the next time.
    pub async fn cancel_update(&self) {
        self.engine.cancel_update();
    }

    /// On a computer, after `get_update`. The app then has to close within a
    /// minute, and is started again.
    pub async fn begin_update(&self) -> Result<(), String> {
        self.engine.begin_update().await
    }

    /// Call it once the app has started and works. A new version is kept only
    /// then. Returns why the last update failed, once. Empty if it did not.
    pub async fn started_well(&self) -> String {
        self.engine.started_well().unwrap_or_default()
    }

    #[frb(ignore)]
    fn updates_shown(&self, known: sharelink_core::Updates) -> Updates {
        let page = known.newer.as_deref().map(sharelink_core::release_page);
        Updates {
            automatic: known.automatic,
            told: known.told,
            can_install: known.newer.is_some() && self.engine.can_update(),
            newer: known.newer.unwrap_or_default(),
            page: page.unwrap_or_default(),
            install_command: sharelink_core::INSTALL_COMMAND.into(),
        }
    }

    /// Turns the automatic check on or off. The user has then been told.
    pub async fn set_automatic_updates(&self, enabled: bool) -> Result<(), String> {
        self.engine.set_automatic_updates(enabled)
    }

    /// Asks GitHub for the newest version. An automatic check does so only if
    /// it is on, and at most once a day.
    pub async fn check_for_update(&self, automatic: bool) -> Result<Updates, String> {
        let found = self.engine.check_for_update(automatic).await;
        found.map(|u| self.updates_shown(u))
    }

    pub async fn devices(&self) -> Result<Vec<Device>, String> {
        let mut about = self.engine.about_devices();
        let known = |d: sharelink_net::PairedDevice| {
            let info = about.remove(&d.id).unwrap_or_default();
            Device {
                system: info.platform.map(system),
                version: info.version,
                removed_us: info.removed_us,
                ..device(d)
            }
        };
        Ok(self.engine.devices()?.into_iter().map(known).collect())
    }

    /// When devices were last on this network. Those never seen are left out.
    #[frb(sync)]
    pub fn last_seen(&self) -> Vec<LastSeen> {
        let seen = |(id, time): (sharelink_net::EndpointId, u64)| LastSeen {
            id: id.to_string(),
            time: i64::try_from(time).unwrap_or(0),
        };
        self.engine.last_seen().into_iter().map(seen).collect()
    }

    /// Looks for devices on this network at once, and shows this one to them.
    pub async fn refresh(&self) {
        self.engine.refresh();
    }

    pub async fn diagnostics(&self) -> Diagnostics {
        let found = self.engine.diagnostics().await;
        let interface = |i: sharelink_net::NetworkInterface| NetworkInterface {
            name: i.name,
            addresses: i.addresses.iter().map(ToString::to_string).collect(),
            problem: i.problem.unwrap_or_default(),
        };
        Diagnostics {
            problem: found.problem.unwrap_or_default(),
            interfaces: found.interfaces.into_iter().map(interface).collect(),
            records: u32::try_from(found.records).unwrap_or(u32::MAX),
            last_record: found.last_record.map(seconds),
            last_announcement: found.last_announcement.map(seconds),
        }
    }

    pub async fn unpair(&self, id: String) -> Result<(), String> {
        self.engine.unpair(parse(&id)?)
    }

    pub async fn begin_pairing(&self) -> Result<OwnInvite, String> {
        let invite = self.engine.begin_pairing()?;
        Ok(OwnInvite {
            link: invite.link,
            name: invite.name,
        })
    }

    pub async fn end_pairing(&self) {
        self.engine.end_pairing();
    }

    pub async fn pair_with_link(&self, link: String) -> Result<String, String> {
        self.engine.pair_with_link(&link).await
    }

    /// Looks for a pairing code in a picture, and keeps nothing of it. `grey`
    /// has one byte for each pixel, row by row.
    pub fn read_code(&self, grey: Vec<u8>, width: u32, height: u32) -> ScannedCode {
        let code = sharelink_core::read_code(&grey, width as usize, height as usize);
        ScannedCode {
            found: code != Scanned::Nothing,
            link: match code {
                Scanned::Link(link) => link,
                Scanned::Nothing | Scanned::OtherCode => String::new(),
            },
        }
    }

    pub async fn pair_nearby(&self, id: String) -> Result<String, String> {
        self.engine.pair_nearby(parse(&id)?).await
    }

    pub async fn answer(&self, question: u32, yes: bool) {
        self.engine.answer(question, yes);
    }

    pub async fn send(&self, to: String, paths: Vec<String>) -> Result<u32, String> {
        let paths = paths.into_iter().map(PathBuf::from).collect();
        self.engine.send(parse(&to)?, paths).await
    }

    /// The files still needed for sending, also after a restart.
    pub async fn unsent_paths(&self) -> Vec<String> {
        let paths = self.engine.unsent_paths();
        paths.iter().map(|p| p.display().to_string()).collect()
    }

    pub async fn cancel(&self, transfer: u32) {
        self.engine.cancel(transfer);
    }

    pub async fn pause(&self, transfer: u32) {
        self.engine.pause(transfer);
    }

    /// If this device receives, it asks the sender until that is there.
    pub async fn resume(&self, transfer: u32) -> Result<(), String> {
        self.engine.resume(transfer)
    }

    /// Newest first.
    pub async fn history(&self) -> Result<Vec<HistoryItem>, String> {
        let item = |e: HistoryEntry| HistoryItem {
            time: i64::try_from(e.time).unwrap_or(0),
            incoming: e.incoming,
            error: e.error.unwrap_or_default(),
            total: i64::try_from(e.total).unwrap_or(i64::MAX),
            peer: e.peer,
            peer_id: e.peer_id,
            label: e.label,
            path: e.path.map(|p| p.display().to_string()).unwrap_or_default(),
        };
        Ok(self.engine.history()?.into_iter().map(item).collect())
    }

    pub async fn clear_history(&self) -> Result<(), String> {
        self.engine.clear_history()
    }

    /// Shows a received file in the file manager, without opening it. Not for
    /// Android.
    pub async fn show_in_folder(&self, path: String) -> Result<(), String> {
        let show = move || sharelink_core::show_in_folder(path.as_ref());
        let shown = tokio::task::spawn_blocking(show).await;
        let shown = shown.map_err(|e| e.to_string())?;
        shown.map_err(|e| e.to_string())
    }

    #[frb(sync)]
    pub fn settings(&self) -> AppSettings {
        let settings = self.engine.settings();
        AppSettings {
            name: settings.name,
            folder: settings.folder.display().to_string(),
            reduce_animations: settings.reduce_animations,
            lan_access: settings.lan_access,
            appearance: match settings.appearance {
                sharelink_core::Appearance::System => Appearance::System,
                sharelink_core::Appearance::Light => Appearance::Light,
                sharelink_core::Appearance::Dark => Appearance::Dark,
            },
            transfer_view: match settings.transfer_view {
                sharelink_core::TransferView::Cards => TransferView::Cards,
                sharelink_core::TransferView::Table => TransferView::Table,
            },
        }
    }

    pub async fn set_settings(&self, settings: AppSettings) -> Result<(), String> {
        self.engine.set_settings(Settings {
            name: settings.name,
            folder: settings.folder.into(),
            reduce_animations: settings.reduce_animations,
            lan_access: settings.lan_access,
            appearance: match settings.appearance {
                Appearance::System => sharelink_core::Appearance::System,
                Appearance::Light => sharelink_core::Appearance::Light,
                Appearance::Dark => sharelink_core::Appearance::Dark,
            },
            transfer_view: match settings.transfer_view {
                TransferView::Cards => sharelink_core::TransferView::Cards,
                TransferView::Table => sharelink_core::TransferView::Table,
            },
        })
    }

    pub async fn lan(&self) -> LanInfo {
        let lan = self.engine.lan();
        LanInfo {
            active: lan.active,
            port: LAN_PORT,
            problem: lan.problem.unwrap_or_default(),
            addresses: lan.addresses.iter().map(ToString::to_string).collect(),
        }
    }

    /// The address typed in for a paired device. Empty if there is none.
    pub async fn saved_address(&self, id: String) -> Result<String, String> {
        let addr = self.engine.saved_address(parse(&id)?);
        Ok(addr.map(|a| a.to_string()).unwrap_or_default())
    }

    /// An empty address removes it.
    pub async fn set_address(&self, id: String, address: String) -> Result<(), String> {
        self.engine.set_address(parse(&id)?, &address)
    }

    /// Fails unless the device answers at its saved address.
    pub async fn try_address(&self, id: String) -> Result<(), String> {
        self.engine.try_address(parse(&id)?).await
    }

    pub async fn stop(&self) {
        self.engine.stop().await;
    }
}

fn open_store(data_folder: Option<String>) -> Result<Store, StartError> {
    let folder = data_folder
        .map(PathBuf::from)
        .or_else(Store::default_folder);
    let folder = folder.ok_or_else(|| "no place to keep data was found".to_string())?;
    Ok(Store::open(&folder).map_err(|e| e.to_string())?)
}

fn seconds(time: SystemTime) -> i64 {
    let time = time.duration_since(UNIX_EPOCH).unwrap_or_default();
    i64::try_from(time.as_secs()).unwrap_or(0)
}

fn parse(id: &str) -> Result<sharelink_net::EndpointId, String> {
    id.parse().map_err(|_| "invalid device ID".into())
}

fn device(d: sharelink_net::PairedDevice) -> Device {
    Device {
        id: d.id.to_string(),
        name: d.name,
        system: None,
        version: None,
        removed_us: false,
    }
}

fn system(platform: Platform) -> DeviceSystem {
    match platform {
        Platform::Linux => DeviceSystem::Linux,
        Platform::Windows => DeviceSystem::Windows,
        Platform::MacOs => DeviceSystem::MacOs,
        Platform::Android => DeviceSystem::Android,
    }
}

fn medium(medium: sharelink_net::Medium) -> Medium {
    match medium {
        sharelink_net::Medium::Wifi => Medium::Wifi,
        sharelink_net::Medium::Cable => Medium::Cable,
        sharelink_net::Medium::Unknown => Medium::Unknown,
    }
}

fn limit(limit: sharelink_net::Limit) -> Limit {
    match limit {
        sharelink_net::Limit::ThisDevice => Limit::ThisDevice,
        sharelink_net::Limit::OtherDevice => Limit::OtherDevice,
        sharelink_net::Limit::Network => Limit::Network,
        sharelink_net::Limit::NetworkOrOther => Limit::NetworkOrOther,
        sharelink_net::Limit::Unclear => Limit::Unclear,
    }
}

/// Sizes fit: the core refuses files larger than a signed 64-bit number.
fn convert(event: Event) -> AppEvent {
    let mut out = AppEvent {
        kind: EventKind::Nearby,
        number: 0,
        peer: String::new(),
        text: String::new(),
        items: Vec::new(),
        links: Vec::new(),
        count: 0,
        bytes: 0,
        incoming: false,
        can_resume: false,
        devices: Vec::new(),
    };
    out.kind = match event {
        Event::Nearby(devices) => {
            out.devices = devices.into_iter().map(device).collect();
            EventKind::Nearby
        }
        Event::PairQuestion {
            question,
            name,
            code,
        } => {
            out.number = question;
            out.peer = name;
            out.text = code.unwrap_or_default();
            EventKind::PairQuestion
        }
        Event::OfferQuestion {
            question,
            from,
            names,
            file_count,
            total,
        } => {
            out.number = question;
            out.peer = from;
            out.items = names;
            out.count = file_count;
            out.bytes = total as i64;
            EventKind::OfferQuestion
        }
        Event::QuestionClosed { question } => {
            out.number = question;
            EventKind::QuestionClosed
        }
        Event::Paired { id, name } => {
            out.items = vec![id.to_string()];
            out.peer = name;
            EventKind::Paired
        }
        Event::PairingFailed { message } => {
            out.text = message;
            EventKind::PairingFailed
        }
        Event::DevicesChanged => EventKind::DevicesChanged,
        Event::Started {
            transfer,
            incoming,
            id,
            peer,
            label,
            total,
            skipped,
        } => {
            out.number = transfer;
            out.items = vec![id.to_string()];
            out.incoming = incoming;
            out.peer = peer;
            out.text = label;
            out.bytes = total as i64;
            out.count = skipped;
            EventKind::Started
        }
        Event::Progress { transfer, done } => {
            out.number = transfer;
            out.bytes = done as i64;
            EventKind::Progress
        }
        Event::Waiting {
            transfer,
            can_resume,
        } => {
            out.number = transfer;
            out.can_resume = can_resume;
            EventKind::Waiting
        }
        Event::Reachable(found) => {
            for (id, by) in found {
                out.items.push(id.to_string());
                out.links.push(Link {
                    medium: medium(by),
                    address: String::new(),
                    round_trip_ms: 0.0,
                    shortest_round_trip_ms: 0.0,
                    lost_percent: 0.0,
                    bytes_per_second: 0,
                    limit: Limit::Unclear,
                });
            }
            EventKind::Reachable
        }
        Event::Link { transfer, link } => {
            out.number = transfer;
            out.links.push(Link {
                medium: medium(link.medium),
                address: link.address.ip().to_string(),
                round_trip_ms: link.report.round_trip.as_secs_f64() * 1e3,
                shortest_round_trip_ms: link.shortest.as_secs_f64() * 1e3,
                lost_percent: link.report.lost_percent(),
                bytes_per_second: i64::try_from(link.speed.unwrap_or(0)).unwrap_or(i64::MAX),
                limit: limit(link.limit),
            });
            EventKind::Link
        }
        Event::Paused {
            transfer,
            reason,
            can_resume,
        } => {
            out.number = transfer;
            out.can_resume = can_resume;
            out.text = reason.unwrap_or_default();
            EventKind::Paused
        }
        Event::Finished {
            transfer,
            paths,
            network,
        } => {
            out.number = transfer;
            out.text = network.map(|n| n.to_string()).unwrap_or_default();
            out.items = paths.iter().map(|p| p.display().to_string()).collect();
            EventKind::Finished
        }
        Event::Failed { transfer, message } => {
            out.number = transfer;
            out.text = message;
            EventKind::Failed
        }
        Event::RemovedOld { files, bytes } => {
            out.count = files;
            out.bytes = i64::try_from(bytes).unwrap_or(i64::MAX);
            EventKind::RemovedOld
        }
    };
    out
}
