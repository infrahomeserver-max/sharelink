//! The interface the app uses. Device IDs are passed as text.

use crate::frb_generated::StreamSink;
use flutter_rust_bridge::{DartFnFuture, frb};
use sharelink_core::{Engine, Event, HistoryEntry, KeyError, Sealer, Settings, Store};
use sharelink_net::Platform;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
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
    /// Counts only what this device sent.
    pub lost_percent: f64,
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
    /// transfer that starts, the ID of the other device.
    pub items: Vec<String>,
    pub links: Vec<Link>,
    /// Files in an offer, or files that were skipped when sending.
    pub count: u32,
    /// Total size, or bytes done.
    pub bytes: i64,
    pub incoming: bool,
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
        let sealer = AppSealer {
            runtime: Handle::current(),
            seal: Box::new(seal),
            open: Box::new(open),
        };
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
        // On a thread of its own, since the app's sealer has to wait.
        let loading = tokio::task::spawn_blocking(move || (store.key(), store));
        let (key, store) = loading.await.map_err(|e| StartError::from(e.to_string()))?;
        let key = key.map_err(|e| StartError {
            key_unreadable: matches!(e, KeyError::Unreadable(_)),
            message: e.to_string(),
        })?;
        let (engine, events) = Engine::start(store, key, true).await?;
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

    #[frb(sync)]
    pub fn source_url(&self) -> String {
        sharelink_core::SOURCE_URL.into()
    }

    /// Opens one of the project's own pages in the browser. Not for Android.
    pub async fn open_page(&self, url: String) -> Result<(), String> {
        sharelink_core::open_page(&url).map_err(|e| e.to_string())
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

    /// Only for transfers this device sends.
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
        }
    }

    pub async fn set_settings(&self, settings: AppSettings) -> Result<(), String> {
        self.engine.set_settings(Settings {
            name: settings.name,
            folder: settings.folder.into(),
            reduce_animations: settings.reduce_animations,
        })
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

type AppFunction = Box<dyn Fn(Vec<u8>) -> DartFnFuture<Vec<u8>> + Send + Sync>;

/// Passes the key to the app and back. Must not be used on an async thread.
struct AppSealer {
    runtime: Handle,
    seal: AppFunction,
    open: AppFunction,
}

impl AppSealer {
    fn call(&self, function: &AppFunction, data: &[u8]) -> std::io::Result<Vec<u8>> {
        let result = self.runtime.block_on(function(data.to_vec()));
        if result.is_empty() {
            return Err(std::io::Error::other("Android's key store refused"));
        }
        Ok(result)
    }
}

impl Sealer for AppSealer {
    fn seal(&self, secret: &[u8]) -> std::io::Result<Vec<u8>> {
        self.call(&self.seal, secret)
    }

    fn open(&self, sealed: &[u8]) -> std::io::Result<Vec<u8>> {
        self.call(&self.open, sealed)
    }
}

impl std::fmt::Debug for AppSealer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("AppSealer")
    }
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
        Event::Paired { name } => {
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
        Event::Waiting { transfer } => {
            out.number = transfer;
            EventKind::Waiting
        }
        Event::Reachable(found) => {
            for (id, by) in found {
                out.items.push(id.to_string());
                out.links.push(Link {
                    medium: medium(by),
                    address: String::new(),
                    round_trip_ms: 0.0,
                    lost_percent: 0.0,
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
                lost_percent: link.report.lost_percent(),
            });
            EventKind::Link
        }
        Event::Paused { transfer, reason } => {
            out.number = transfer;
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
