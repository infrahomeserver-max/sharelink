//! This device's key and the list of paired devices, in a private folder.

use crate::history::{self, HistoryEntry};
use crate::key::{self, KeyError};
use crate::lan;
use crate::unsent::{self, Unsent};
use crate::update::{UpdateState, Version};
use sharelink_net::{
    About, DiscoveryKey, EndpointId, PairedDevice, Platform, SecretKey, clean_name,
};
use sharelink_seal::Sealer;
use std::collections::HashMap;
use std::fs::{self, OpenOptions};
use std::io::{Error, ErrorKind, Result, Write};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;

/// What the user can change.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Settings {
    /// Name other devices see when pairing.
    pub name: String,
    /// Where received files go.
    pub folder: PathBuf,
    /// Show changes at once instead of moving them.
    pub reduce_animations: bool,
    /// Use a fixed port, and the addresses typed in for paired devices.
    pub lan_access: bool,
    pub appearance: Appearance,
    pub transfer_view: TransferView,
}

/// How the app lists transfers.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum TransferView {
    #[default]
    Cards,
    Table,
}

impl TransferView {
    /// Cards, unless the table was chosen. Also for words of newer versions.
    fn from_word(word: Option<&str>) -> Self {
        match word {
            Some("table") => Self::Table,
            _ => Self::Cards,
        }
    }

    fn word(self) -> &'static str {
        match self {
            Self::Cards => "cards",
            Self::Table => "table",
        }
    }
}

/// Whether the app is light or dark.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Appearance {
    /// Like the rest of the system.
    System,
    Light,
    #[default]
    Dark,
}

impl Appearance {
    /// Without a word, nothing was saved yet. Unknown words count as the
    /// system's, since a newer version may have written them.
    fn from_word(word: Option<&str>) -> Self {
        match word {
            None => Self::default(),
            Some("light") => Self::Light,
            Some("dark") => Self::Dark,
            Some(_) => Self::System,
        }
    }

    fn word(self) -> &'static str {
        match self {
            Self::System => "system",
            Self::Light => "light",
            Self::Dark => "dark",
        }
    }
}

/// What a paired device last said about itself, besides its name.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DeviceInfo {
    pub platform: Option<Platform>,
    pub version: Option<String>,
    /// It has removed this device. Both must pair again to exchange files.
    pub removed_us: bool,
}

/// The name this computer gives itself.
pub fn device_name() -> String {
    let from_env = ["HOSTNAME", "COMPUTERNAME"]
        .iter()
        .find_map(|v| std::env::var(v).ok());
    from_env
        .or_else(|| fs::read_to_string("/etc/hostname").ok())
        .map(|n| n.trim().to_owned())
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| "computer".into())
}

fn downloads_folder() -> PathBuf {
    let home = std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" });
    let home = home.map(PathBuf::from).unwrap_or_default();
    let downloads = home.join("Downloads");
    if downloads.is_dir() { downloads } else { home }
}

#[derive(Debug, Clone)]
pub struct Store {
    folder: PathBuf,
    sealer: Option<Arc<dyn Sealer>>,
}

impl Store {
    /// Opens the folder, creating it if needed. On Linux and macOS, only this
    /// user can open it afterwards.
    pub fn open(folder: &Path) -> Result<Self> {
        #[cfg(unix)]
        make_private(folder)?;
        #[cfg(not(unix))]
        fs::create_dir_all(folder)?;
        Ok(Self {
            folder: folder.into(),
            sealer: sharelink_seal::system(),
        })
    }

    /// For Android, where only the app can reach the system's encryption.
    pub fn with_sealer(self, sealer: Arc<dyn Sealer>) -> Self {
        Self {
            sealer: Some(sealer),
            ..self
        }
    }

    pub fn folder(&self) -> &Path {
        &self.folder
    }

    /// The usual place for this user, if the system names one.
    pub fn default_folder() -> Option<PathBuf> {
        let var = |name| {
            std::env::var_os(name)
                .filter(|v| !v.is_empty())
                .map(PathBuf::from)
        };
        let base = if cfg!(windows) {
            var("LOCALAPPDATA")?
        } else if cfg!(target_os = "macos") {
            var("HOME")?.join("Library/Application Support")
        } else {
            var("XDG_DATA_HOME").or_else(|| Some(var("HOME")?.join(".local/share")))?
        };
        Some(base.join("sharelink"))
    }

    /// Loads this device's private key, creating it on first use. One that is
    /// not sealed yet is sealed, if the system can do that.
    pub fn key(&self) -> std::result::Result<SecretKey, KeyError> {
        key::load(&self.folder, self.sealer.as_deref())
    }

    /// Forgets the key and everything that depends on it: the paired devices,
    /// and what was being sent to them. The next key is a new identity, so
    /// every device must be paired again.
    pub fn start_over(&self) -> Result<()> {
        // The key goes last. If this stops halfway, it can be repeated.
        key::remove(&self.devices_path())?;
        key::remove(&self.folder.join("unsent"))?;
        key::remove(&self.folder.join("seen"))?;
        key::remove(&self.folder.join("about"))?;
        key::remove(&self.folder.join("addresses"))?;
        key::delete(&self.folder)
    }

    /// Settings that were never saved have their default value.
    pub fn settings(&self) -> Result<Settings> {
        let text = match fs::read_to_string(self.folder.join("settings")) {
            Ok(text) => text,
            Err(e) if e.kind() == ErrorKind::NotFound => String::new(),
            Err(e) => return Err(e),
        };
        let get = |key: &str| {
            text.lines()
                .filter_map(|line| line.split_once('\t'))
                .find(|(k, _)| *k == key)
                .map(|(_, value)| value.to_owned())
        };
        Ok(Settings {
            name: get("name").unwrap_or_else(device_name),
            folder: get("folder").map_or_else(downloads_folder, PathBuf::from),
            reduce_animations: get("reduce_animations").as_deref() == Some("yes"),
            lan_access: get("lan_access").as_deref() == Some("yes"),
            appearance: Appearance::from_word(get("theme").as_deref()),
            transfer_view: TransferView::from_word(get("transfers").as_deref()),
        })
    }

    pub fn save_settings(&self, settings: &Settings) -> Result<()> {
        // Like others will see it.
        let name = clean_name(&settings.name)
            .ok_or_else(|| invalid("the name needs at least one visible character"))?;
        // Each setting is one line of text.
        let folder = settings
            .folder
            .to_str()
            .filter(|f| !f.contains(['\n', '\r']));
        let folder = folder.ok_or_else(|| invalid("this folder name is not supported"))?;
        let word = |on| if on { "yes" } else { "no" };
        let (reduce, lan) = (word(settings.reduce_animations), word(settings.lan_access));
        let theme = settings.appearance.word();
        let transfers = settings.transfer_view.word();
        let text = format!(
            "name\t{name}\nfolder\t{folder}\nreduce_animations\t{reduce}\nlan_access\t{lan}\n\
             theme\t{theme}\ntransfers\t{transfers}\n"
        );
        self.replace("settings", &text)
    }

    pub fn devices(&self) -> Result<Vec<PairedDevice>> {
        let path = self.devices_path();
        let text = match fs::read_to_string(&path) {
            Ok(text) => text,
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(Vec::new()),
            Err(e) => return Err(e),
        };
        text.lines()
            .map(|line| {
                let (id, rest) = line.split_once('\t').ok_or_else(|| damaged(&path))?;
                let id = id.parse().map_err(|_| damaged(&path))?;
                // Lines from before there were discovery keys have only a name.
                let (key, name) = match rest.split_once('\t') {
                    Some((key, name)) => (key, name),
                    None => ("", rest),
                };
                let key = match key {
                    "" => None,
                    key => Some(key_from_hex(key).ok_or_else(|| damaged(&path))?),
                };
                let name = name.into();
                Ok(PairedDevice { id, name, key })
            })
            .collect()
    }

    pub fn is_paired(&self, id: EndpointId) -> Result<bool> {
        Ok(self.devices()?.iter().any(|d| d.id == id))
    }

    /// Adds a device, or updates its name.
    pub fn add(&self, device: PairedDevice) -> Result<()> {
        let id = device.id;
        let mut devices = self.devices()?;
        devices.retain(|d| d.id != id);
        devices.push(device);
        self.save(&devices)?;
        self.mark_removed(id, false).map(|_| ())
    }

    /// Notes whether a paired device has removed this one. Returns whether that
    /// is new.
    pub fn mark_removed(&self, id: EndpointId, removed: bool) -> Result<bool> {
        let devices = self.devices()?;
        let mut all = self.about();
        let known = all.get(&id).is_some_and(|info| info.removed_us);
        if known == removed || !devices.iter().any(|d| d.id == id) {
            return Ok(false);
        }
        all.entry(id).or_default().removed_us = removed;
        self.save_about(&devices, &all)?;
        Ok(true)
    }

    pub fn remove(&self, id: EndpointId) -> Result<()> {
        let mut devices = self.devices()?;
        devices.retain(|d| d.id != id);
        self.save(&devices)?;
        self.set_address(id, None)
    }

    /// The addresses the user typed in for paired devices.
    pub fn addresses(&self) -> HashMap<EndpointId, SocketAddr> {
        let text = fs::read(self.folder.join("addresses")).unwrap_or_default();
        lan::parse(&String::from_utf8_lossy(&text))
    }

    /// Keeps the address of a device, or forgets it.
    pub fn set_address(&self, id: EndpointId, addr: Option<SocketAddr>) -> Result<()> {
        let mut all = self.addresses();
        let old = match addr {
            Some(addr) => all.insert(id, addr),
            None => all.remove(&id),
        };
        if old == addr {
            return Ok(());
        }
        self.replace("addresses", &lan::format(&all))
    }

    /// Keeps what a paired device says about itself. What it does not say stays
    /// as it was. Returns whether anything changed.
    pub fn met(&self, id: EndpointId, about: &About) -> Result<bool> {
        let mut devices = self.devices()?;
        let Some(device) = devices.iter_mut().find(|d| d.id == id) else {
            return Ok(false);
        };
        let mut changed = false;
        if let Some(name) = &about.name
            && *name != device.name
        {
            device.name.clone_from(name);
            self.save(&devices)?;
            changed = true;
        }
        let mut all = self.about();
        let known = all.entry(id).or_default();
        let new = DeviceInfo {
            platform: about.platform.or(known.platform),
            version: about.version.clone().or_else(|| known.version.clone()),
            // It would not talk to a device that it removed.
            removed_us: false,
        };
        if *known != new {
            *known = new;
            self.save_about(&devices, &all)?;
            changed = true;
        }
        Ok(changed)
    }

    /// What paired devices said about themselves. Only for the screen, so
    /// damaged lines are left out.
    pub fn about(&self) -> HashMap<EndpointId, DeviceInfo> {
        let text = fs::read(self.folder.join("about")).unwrap_or_default();
        let entry = |line: &str| {
            let mut fields = line.split('\t');
            let id = fields.next()?.parse().ok()?;
            let platform = Platform::parse(fields.next()?);
            let version = fields.next()?;
            let version = (!version.is_empty()).then(|| version.to_owned());
            let info = DeviceInfo {
                platform,
                version,
                removed_us: fields.next() == Some("removed"),
            };
            Some((id, info))
        };
        let text = String::from_utf8_lossy(&text);
        text.lines().filter_map(entry).collect()
    }

    /// Keeps only devices that are paired.
    fn save_about(
        &self,
        devices: &[PairedDevice],
        all: &HashMap<EndpointId, DeviceInfo>,
    ) -> Result<()> {
        let line = |d: &PairedDevice| {
            let info = all.get(&d.id)?;
            let platform = info.platform.map_or("", Platform::as_str);
            let version = info.version.as_deref().unwrap_or_default();
            let removed = if info.removed_us { "removed" } else { "" };
            Some(format!("{}\t{platform}\t{version}\t{removed}\n", d.id))
        };
        let text: String = devices.iter().filter_map(line).collect();
        self.replace("about", &text)
    }

    /// Finds a paired device by name or ID. Names need not be unique.
    pub fn find(&self, name_or_id: &str) -> Result<PairedDevice> {
        let mut devices = self.devices()?;
        devices.retain(|d| d.name == name_or_id || d.id.to_string() == name_or_id);
        match devices.len() {
            1 => Ok(devices.remove(0)),
            0 => Err(Error::new(
                ErrorKind::NotFound,
                format!("no paired device called {name_or_id}"),
            )),
            _ => Err(Error::new(
                ErrorKind::InvalidInput,
                format!("several devices are called {name_or_id}. Use the ID"),
            )),
        }
    }

    /// Transfers that have ended, oldest first.
    pub fn history(&self) -> Result<Vec<HistoryEntry>> {
        match fs::read(self.folder.join("history")) {
            Ok(bytes) => Ok(history::parse(&String::from_utf8_lossy(&bytes))),
            Err(e) if e.kind() == ErrorKind::NotFound => Ok(Vec::new()),
            Err(e) => Err(e),
        }
    }

    pub fn add_history(&self, entry: HistoryEntry) -> Result<()> {
        let mut entries = self.history()?;
        entries.push(entry);
        let old = entries.len().saturating_sub(history::KEPT);
        self.replace("history", &history::format(&entries[old..]))
    }

    pub fn clear_history(&self) -> Result<()> {
        match fs::remove_file(self.folder.join("history")) {
            Err(e) if e.kind() != ErrorKind::NotFound => Err(e),
            _ => Ok(()),
        }
    }

    /// What was still being sent when the app closed.
    pub fn unsent(&self) -> Result<Vec<Unsent>> {
        match fs::read(self.folder.join("unsent")) {
            Ok(bytes) => Ok(unsent::parse(&String::from_utf8_lossy(&bytes))),
            Err(e) if e.kind() == ErrorKind::NotFound => Ok(Vec::new()),
            Err(e) => Err(e),
        }
    }

    pub fn save_unsent<'a>(&self, all: impl IntoIterator<Item = &'a Unsent>) -> Result<()> {
        self.replace("unsent", &unsent::format(all))
    }

    /// When each paired device was last on this network, in seconds since 1970.
    /// Only a hint, so damaged lines are left out.
    pub fn last_seen(&self) -> HashMap<EndpointId, u64> {
        let text = fs::read(self.folder.join("seen")).unwrap_or_default();
        let entry = |line: &str| {
            let (id, time) = line.split_once('\t')?;
            Some((id.parse().ok()?, time.parse().ok()?))
        };
        let text = String::from_utf8_lossy(&text);
        text.lines().filter_map(entry).collect()
    }

    /// Keeps only devices that are paired.
    pub fn save_last_seen(&self, seen: &HashMap<EndpointId, u64>) -> Result<()> {
        let devices = self.devices()?;
        let line = |d: &PairedDevice| Some(format!("{}\t{}\n", d.id, seen.get(&d.id)?));
        let text: String = devices.iter().filter_map(line).collect();
        self.replace("seen", &text)
    }

    /// What is known about updates. Anything unclear about the user's choice
    /// counts as off.
    pub(crate) fn update_state(&self) -> Result<UpdateState> {
        let text = match fs::read(self.folder.join("updates")) {
            Ok(bytes) => String::from_utf8_lossy(&bytes).into_owned(),
            Err(e) if e.kind() == ErrorKind::NotFound => return Ok(UpdateState::default()),
            Err(e) => return Err(e),
        };
        let get = |key: &str| {
            let mut fields = text.lines().filter_map(|line| line.split_once('\t'));
            fields.find(|(k, _)| *k == key).map(|(_, value)| value)
        };
        Ok(UpdateState {
            automatic: get("automatic") == Some("yes"),
            told: get("told") == Some("yes"),
            checked: get("checked").and_then(|time| time.parse().ok()),
            found: get("found").and_then(Version::parse),
        })
    }

    pub(crate) fn save_update_state(&self, state: &UpdateState) -> Result<()> {
        let word = |on| if on { "yes" } else { "no" };
        let (automatic, told) = (word(state.automatic), word(state.told));
        let mut text = format!("automatic\t{automatic}\ntold\t{told}\n");
        if let Some(time) = state.checked {
            text += &format!("checked\t{time}\n");
        }
        if let Some(version) = state.found {
            text += &format!("found\t{version}\n");
        }
        self.replace("updates", &text)
    }

    fn devices_path(&self) -> PathBuf {
        self.folder.join("devices")
    }

    fn save(&self, devices: &[PairedDevice]) -> Result<()> {
        // The peer chose the name, so it must not be able to add a line.
        let clean = |name: &str| name.replace(|c: char| c.is_control(), " ");
        let text: String = devices
            .iter()
            .map(|d| {
                let key = d.key.as_ref().map(key_to_hex).unwrap_or_default();
                format!("{}\t{key}\t{}\n", d.id, clean(&d.name))
            })
            .collect();
        self.replace("devices", &text)
    }

    /// Replaces a file in one step, so that a crash cannot leave half of it.
    fn replace(&self, name: &str, text: &str) -> Result<()> {
        let temp = self
            .folder
            .join(format!("{name}.{}.tmp", std::process::id()));
        let _ = fs::remove_file(&temp);
        write_private(&temp, text.as_bytes())?;
        fs::rename(&temp, self.folder.join(name))
    }
}

fn key_to_hex(key: &DiscoveryKey) -> String {
    let bytes = key.to_bytes();
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn key_from_hex(hex: &str) -> Option<DiscoveryKey> {
    let hex = hex.as_bytes();
    if hex.len() != 64 {
        return None;
    }
    let digit = |b: u8| char::from(b).to_digit(16);
    let mut key = [0; 32];
    for (byte, pair) in key.iter_mut().zip(hex.as_chunks::<2>().0) {
        *byte = (digit(pair[0])? * 16 + digit(pair[1])?) as u8;
    }
    Some(DiscoveryKey::from_bytes(key))
}

fn invalid(message: &str) -> Error {
    Error::new(ErrorKind::InvalidInput, message)
}

fn damaged(path: &Path) -> Error {
    Error::new(
        ErrorKind::InvalidData,
        format!("{} is damaged", path.display()),
    )
}

/// Creates the folder for this user only, or closes an existing one to others.
#[cfg(unix)]
fn make_private(folder: &Path) -> Result<()> {
    use std::os::unix::fs::{DirBuilderExt, PermissionsExt};
    if let Some(parent) = folder.parent() {
        fs::create_dir_all(parent)?;
    }
    match fs::DirBuilder::new().mode(0o700).create(folder) {
        Err(e) if e.kind() != ErrorKind::AlreadyExists => return Err(e),
        _ => {}
    }
    if fs::metadata(folder)?.permissions().mode() & 0o077 == 0 {
        return Ok(());
    }
    // Earlier versions left it open. A folder that the user chose by mistake,
    // such as their home folder, must stay as it is.
    if !key::exists(folder) && fs::read_dir(folder)?.next().is_some() {
        return Err(invalid(
            "the folder for this device's key has other files in it, and other users can open it. \
             Choose an empty folder",
        ));
    }
    fs::set_permissions(folder, fs::Permissions::from_mode(0o700))
}

/// Creates a file that only this user can read.
pub(crate) fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = options.open(path)?;
    file.write_all(bytes)?;
    file.sync_all()
}
