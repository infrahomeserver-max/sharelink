//! The interface the app uses. Device IDs are passed as text.

use crate::frb_generated::StreamSink;
use flutter_rust_bridge::frb;
use sharelink_core::{Engine, Event, HistoryEntry, Settings, Store};
use std::path::PathBuf;
use std::sync::Mutex;
use tokio::sync::mpsc::UnboundedReceiver;

pub struct Device {
    pub id: String,
    pub name: String,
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
    pub label: String,
}

pub enum EventKind {
    Nearby,
    /// `items` has the IDs of the paired devices on this network.
    Reachable,
    PairQuestion,
    OfferQuestion,
    QuestionClosed,
    Paired,
    PairingFailed,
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
    /// Pairing code, transfer label, error message or reason for a pause.
    pub text: String,
    /// File names of an offer, paths of received files, or device IDs.
    pub items: Vec<String>,
    /// Files in an offer, or files that were skipped when sending.
    pub count: u32,
    /// Total size, or bytes done.
    pub bytes: i64,
    pub incoming: bool,
    pub devices: Vec<Device>,
}

#[frb(opaque)]
pub struct AppEngine {
    engine: Engine,
    events: Mutex<Option<UnboundedReceiver<Event>>>,
}

impl AppEngine {
    /// `data_folder` holds the key, settings and paired devices. Without one,
    /// the usual place for this user is used.
    pub async fn start(data_folder: Option<String>) -> Result<AppEngine, String> {
        let folder = data_folder.map(PathBuf::from);
        let folder = folder
            .or_else(Store::default_folder)
            .ok_or("no place to keep data was found")?;
        let store = Store::open(&folder).map_err(|e| e.to_string())?;
        let (engine, events) = Engine::start(store, true).await?;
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

    pub async fn devices(&self) -> Result<Vec<Device>, String> {
        Ok(self.engine.devices()?.into_iter().map(device).collect())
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
            label: e.label,
        };
        Ok(self.engine.history()?.into_iter().map(item).collect())
    }

    pub async fn clear_history(&self) -> Result<(), String> {
        self.engine.clear_history()
    }

    #[frb(sync)]
    pub fn settings(&self) -> AppSettings {
        let settings = self.engine.settings();
        AppSettings {
            name: settings.name,
            folder: settings.folder.display().to_string(),
        }
    }

    pub async fn set_settings(&self, settings: AppSettings) -> Result<(), String> {
        self.engine.set_settings(Settings {
            name: settings.name,
            folder: settings.folder.into(),
        })
    }

    pub async fn stop(&self) {
        self.engine.stop().await;
    }
}

fn parse(id: &str) -> Result<sharelink_net::EndpointId, String> {
    id.parse().map_err(|_| "invalid device ID".into())
}

fn device(d: sharelink_net::PairedDevice) -> Device {
    Device {
        id: d.id.to_string(),
        name: d.name,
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
        Event::Started {
            transfer,
            incoming,
            peer,
            label,
            total,
            skipped,
        } => {
            out.number = transfer;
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
        Event::Reachable(ids) => {
            out.items = ids.iter().map(ToString::to_string).collect();
            EventKind::Reachable
        }
        Event::Paused { transfer, reason } => {
            out.number = transfer;
            out.text = reason.unwrap_or_default();
            EventKind::Paused
        }
        Event::Finished { transfer, paths } => {
            out.number = transfer;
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
