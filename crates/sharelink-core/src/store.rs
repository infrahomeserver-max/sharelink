//! This device's key and the list of paired devices, in a private folder.

use sharelink_net::{EndpointId, PairedDevice, SecretKey};
use std::fs::{self, OpenOptions};
use std::io::{Error, ErrorKind, Result, Write};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone)]
pub struct Store {
    folder: PathBuf,
}

impl Store {
    /// Opens the folder, creating it if needed.
    pub fn open(folder: &Path) -> Result<Self> {
        fs::create_dir_all(folder)?;
        Ok(Self {
            folder: folder.into(),
        })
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

    /// Loads this device's private key, creating it on first use.
    pub fn key(&self) -> Result<SecretKey> {
        let path = self.folder.join("device.key");
        match fs::read(&path) {
            Ok(bytes) => {
                let bytes = <[u8; 32]>::try_from(bytes).map_err(|_| damaged(&path))?;
                Ok(SecretKey::from_bytes(&bytes))
            }
            Err(e) if e.kind() == ErrorKind::NotFound => {
                let key = SecretKey::generate();
                write_private(&path, &key.to_bytes())?;
                Ok(key)
            }
            Err(e) => Err(e),
        }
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
                let (id, name) = line.split_once('\t').ok_or_else(|| damaged(&path))?;
                let id = id.parse().map_err(|_| damaged(&path))?;
                let name = name.into();
                Ok(PairedDevice { id, name })
            })
            .collect()
    }

    pub fn is_paired(&self, id: EndpointId) -> Result<bool> {
        Ok(self.devices()?.iter().any(|d| d.id == id))
    }

    /// Adds a device, or updates its name.
    pub fn add(&self, device: PairedDevice) -> Result<()> {
        let mut devices = self.devices()?;
        devices.retain(|d| d.id != device.id);
        devices.push(device);
        self.save(&devices)
    }

    pub fn remove(&self, id: EndpointId) -> Result<()> {
        let mut devices = self.devices()?;
        devices.retain(|d| d.id != id);
        self.save(&devices)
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

    fn devices_path(&self) -> PathBuf {
        self.folder.join("devices")
    }

    fn save(&self, devices: &[PairedDevice]) -> Result<()> {
        // The peer chose the name, so it must not be able to add a line.
        let clean = |name: &str| name.replace(|c: char| c.is_control(), " ");
        let text: String = devices
            .iter()
            .map(|d| format!("{}\t{}\n", d.id, clean(&d.name)))
            .collect();
        let temp = self
            .folder
            .join(format!("devices.{}.tmp", std::process::id()));
        let _ = fs::remove_file(&temp);
        write_private(&temp, text.as_bytes())?;
        fs::rename(&temp, self.devices_path())
    }
}

fn damaged(path: &Path) -> Error {
    Error::new(
        ErrorKind::InvalidData,
        format!("{} is damaged", path.display()),
    )
}

/// Creates a file that only this user can read.
fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = options.open(path)?;
    file.write_all(bytes)?;
    file.sync_all()
}
