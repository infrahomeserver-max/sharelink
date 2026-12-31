//! Replaces the app on a computer with a version that was downloaded and
//! checked. Android does that itself. See `docs/SPEC.md`, section 9.6.
//!
//! 1. The app unpacks the new version beside its own folder, and asks it which
//!    version it is and for which system.
//! 2. It starts a helper, which is the new version's own program with a special
//!    argument, and closes.
//! 3. The helper waits for that, renames the two folders and starts the new
//!    version. If that does not report a good start, the old one comes back.
//!
//! Everything in between is in one folder next to the app, so that each step is
//! a rename. The old version is deleted only after the new one has started.

use crate::update::Version;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::{BufRead, BufReader, Error, Read, Result as IoResult, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::channel;
use std::sync::{Mutex, PoisonError};
use std::thread::sleep;
use std::time::{Duration, Instant, SystemTime};

/// The folder in the download, and in it the program.
pub(crate) const TOP: &str = if cfg!(target_os = "macos") {
    "sharelink_app.app"
} else {
    "sharelink-app"
};
pub(crate) const PROGRAM: &str = if cfg!(target_os = "macos") {
    "Contents/MacOS/sharelink_app"
} else if cfg!(windows) {
    "sharelink_app.exe"
} else {
    "sharelink_app"
};
const SYSTEM: &str = if cfg!(target_os = "macos") {
    "macos"
} else if cfg!(windows) {
    "windows"
} else {
    "linux"
};

const WORK: &str = ".sharelink-update";
/// Which version a program is. Its answer is one line.
pub const ASK_VERSION: &str = "--sharelink-version";
/// Followed by the folder of the app and the new version.
pub const FINISH_UPDATE: &str = "--sharelink-finish-update";

/// Notes in the work folder. The helper has begun:
const BUSY: &str = "busy";
/// The new version is in place, and has not reported yet.
const SWAPPED: &str = "swapped";
/// The new version writes its number here.
const STARTED: &str = "started";
/// Why the old version is back.
const FAILED: &str = "failed";
/// Longer than the helper ever takes.
const BUSY_LIMIT: Duration = Duration::from_secs(600);

type Result<T> = std::result::Result<T, String>;

/// How long the steps may take.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    /// For the app to close.
    pub close: Duration,
    /// For a rename. Windows keeps files locked for a moment after a program
    /// has ended, and virus scanners look at new ones.
    pub rename: Duration,
    /// For the new version to report. The first start is slow where the system
    /// looks at new programs.
    pub start: Duration,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            close: Duration::from_secs(60),
            rename: Duration::from_secs(15),
            start: Duration::from_secs(90),
        }
    }
}

/// Where the app is, and where it works on the update.
#[derive(Debug, Clone)]
pub struct Place {
    root: PathBuf,
    work: PathBuf,
}

impl Place {
    /// `None` if this program is not an installed app.
    pub(crate) fn here() -> Option<Self> {
        let program = std::env::current_exe().ok()?;
        // Windows' own form of full paths is not understood by all programs.
        let program = if cfg!(windows) {
            program
        } else {
            program.canonicalize().ok()?
        };
        let depth = Path::new(PROGRAM).components().count();
        Self::at(program.ancestors().nth(depth)?).ok()
    }

    /// Fails if this folder is not one of the app and nothing else.
    pub fn at(root: &Path) -> Result<Self> {
        if !root.is_absolute() || !belongs(root) {
            return Err("this is not a folder of Sharelink".into());
        }
        let parent = root.parent().ok_or("the folder has no place beside it")?;
        Ok(Self {
            root: root.into(),
            work: parent.join(WORK),
        })
    }

    /// Where the app's folder is.
    pub(crate) fn parent(&self) -> &Path {
        self.work.parent().unwrap_or(&self.work)
    }

    /// Whether the app may be replaced without asking for more rights.
    pub(crate) fn is_writable(&self) -> bool {
        let test = format!("{WORK}-test-{}", std::process::id());
        let test = self.parent().join(test);
        if private_folder(&test).is_err() {
            return false;
        }
        let same = same_owner(&test, &self.root);
        fs::remove_dir(&test).is_ok() && same
    }

    fn note(&self, name: &str) -> PathBuf {
        self.work.join(name)
    }

    fn new_version(&self) -> PathBuf {
        self.work.join("new").join(TOP)
    }

    fn old_version(&self) -> PathBuf {
        self.work.join("old")
    }

    /// Unpacks a checked download, and makes sure that it is what it should be.
    pub(crate) fn unpack(&self, archive: &Path, version: Version) -> Result<()> {
        let prepared = self.try_unpack(archive, version);
        if prepared.is_err() {
            let _ = fs::remove_dir_all(&self.work);
        }
        prepared
    }

    fn try_unpack(&self, archive: &Path, version: Version) -> Result<()> {
        let failed = |e: Error| format!("the update could not be unpacked: {e}");
        if self.is_busy() {
            return Err("an update is already running".into());
        }
        if self.work.symlink_metadata().is_ok() {
            fs::remove_dir_all(&self.work).map_err(failed)?;
        }
        private_folder(&self.work).map_err(failed)?;
        let into = self.work.join("new");
        fs::create_dir(&into).map_err(failed)?;
        let status = unpacker(archive, &into).stdin(Stdio::null()).output();
        if !status.map_err(failed)?.status.success() {
            return Err("the update could not be unpacked".into());
        }
        let wrong = || format!("the download is not Sharelink {version} for this system");
        let mut names = fs::read_dir(&into).map_err(failed)?.flatten();
        let only = names.next().is_some_and(|e| e.file_name() == TOP) && names.next().is_none();
        if !only || !belongs(&self.new_version()) {
            return Err(wrong());
        }
        let answer = ask_version(&self.new_version().join(PROGRAM), self.parent());
        if answer.as_deref() != Some(description(&version.to_string()).as_str()) {
            return Err(wrong());
        }
        Ok(())
    }

    /// Starts the helper. The app then has to close within a minute: the helper
    /// changes nothing before that.
    pub(crate) fn start_helper(&self, version: Version) -> Result<()> {
        let started = self.try_start_helper(version);
        if started.is_err() {
            let _ = fs::remove_dir_all(&self.work);
        }
        started
    }

    fn try_start_helper(&self, version: Version) -> Result<()> {
        let failed = |e: Error| format!("the update could not be started: {e}");
        let program = self.helper().map_err(failed)?;
        let mut command = Command::new(program);
        command.arg(FINISH_UPDATE).arg(&self.root);
        command.arg(version.to_string());
        // Not in the folder of the app, which Windows would then not rename.
        command.current_dir(self.parent());
        command.stdin(Stdio::piped()).stdout(Stdio::piped());
        let mut child = detached(&mut command).spawn().map_err(failed)?;
        let answer = child.stdout.take();
        let ready = answer.is_some_and(|out| first_line(out).as_deref() == Some(BUSY));
        if !ready {
            let _ = child.kill();
            let _ = child.wait();
            return Err("the helper that installs the update did not start".into());
        }
        // Its input ends when this program does, which is what it waits for.
        // So it has to stay open until then.
        let mut open = HELPER.lock().unwrap_or_else(PoisonError::into_inner);
        *open = Some(child);
        Ok(())
    }

    /// The program that replaces the folders. Windows cannot rename a folder
    /// while a program in it runs, so there it gets a folder of its own. All
    /// libraries it needs are next to it.
    fn helper(&self) -> IoResult<PathBuf> {
        let new = self.new_version();
        if !cfg!(windows) {
            return Ok(new.join(PROGRAM));
        }
        let folder = self.work.join("helper");
        fs::create_dir(&folder)?;
        for entry in fs::read_dir(&new)? {
            let entry = entry?;
            if entry.file_type()?.is_file() {
                fs::copy(entry.path(), folder.join(entry.file_name()))?;
            }
        }
        Ok(folder.join(PROGRAM))
    }

    /// Whether a helper is at work, so that nothing may be deleted.
    fn is_busy(&self) -> bool {
        let written = fs::metadata(self.note(BUSY)).and_then(|m| m.modified());
        written.is_ok_and(|time| {
            let age = SystemTime::now().duration_since(time);
            age.is_ok_and(|age| age < BUSY_LIMIT)
        })
    }

    /// Called once the app has started well. Tells the helper so, if this is a
    /// new version that it waits for, and cleans up otherwise. Returns why the
    /// last update failed, once.
    pub fn report_start(&self, version: &str) -> Option<String> {
        if self.work.symlink_metadata().is_err() {
            return None;
        }
        if self.is_busy() {
            if self.note(SWAPPED).exists() {
                // In one step, so that the helper never reads half of it.
                let half = self.note("half");
                let written = fs::write(&half, version);
                let _ = written.and_then(|()| fs::rename(&half, self.note(STARTED)));
            }
            return None;
        }
        let failed = fs::File::open(self.note(FAILED)).ok().map(|file| {
            let mut text = Vec::new();
            let _ = file.take(1000).read_to_end(&mut text);
            String::from_utf8_lossy(&text).into_owned()
        });
        let _ = fs::remove_dir_all(&self.work);
        failed
    }

    /// What the helper does. Returns whether the new version runs.
    fn finish(&self, version: &str, limits: Limits) -> bool {
        let mut out = std::io::stdout();
        let ready = fs::write(self.note(BUSY), "")
            .and_then(|()| writeln!(out, "{BUSY}"))
            .and_then(|()| out.flush());
        if ready.is_err() || !input_ends(limits.close) {
            // The app still runs, and stays as it is.
            let _ = fs::remove_dir_all(&self.work);
            return false;
        }
        let Err(why) = self.replace(version, limits) else {
            // One by one, since deleting a folder stops at the first file that
            // cannot be deleted. Windows keeps this program's own files, which
            // the next start of the app deletes.
            let _ = fs::remove_dir_all(self.old_version());
            let _ = fs::remove_dir_all(self.work.join("new"));
            for note in [SWAPPED, STARTED, BUSY] {
                let _ = fs::remove_file(self.note(note));
            }
            let _ = fs::remove_dir_all(&self.work);
            return true;
        };
        let _ = fs::write(self.note(FAILED), why);
        let _ = fs::remove_file(self.note(BUSY));
        // Only if there is one. If even the way back failed, `install.sh` or
        // `install.ps1` repairs it.
        if self.root.join(PROGRAM).exists() {
            let _ = start(&self.root, false);
        }
        false
    }

    fn replace(&self, version: &str, limits: Limits) -> Result<()> {
        let (new, old) = (self.new_version(), self.old_version());
        let moved = |from: &Path, to: &Path| rename(from, to, limits.rename);
        moved(&self.root, &old)
            .map_err(|e| format!("the old version could not be replaced: {e}"))?;
        if let Err(e) = moved(&new, &self.root) {
            let back = moved(&old, &self.root);
            let lost = back.map_or_else(|e| format!(". The old one is lost: {e}"), |()| "".into());
            return Err(format!(
                "the new version could not be put in place: {e}{lost}"
            ));
        }
        let mut child = fs::write(self.note(SWAPPED), "")
            .and_then(|()| start(&self.root, true))
            .ok();
        if self.has_started(version, child.as_mut(), limits.start) {
            return Ok(());
        }
        // A version that hangs must not run beside the old one.
        if let Some(mut child) = child {
            let _ = child.kill();
            let _ = child.wait();
        }
        stop_all(&self.root);
        let _ = fs::remove_file(self.note(SWAPPED));
        moved(&self.root, &new)
            .and_then(|()| moved(&old, &self.root))
            .map_err(|e| format!("the new version did not start, and cannot be removed: {e}"))?;
        Err("the new version did not start".into())
    }

    fn has_started(&self, version: &str, mut child: Option<&mut Child>, limit: Duration) -> bool {
        let started = || {
            let text = fs::read_to_string(self.note(STARTED));
            text.is_ok_and(|text| text == version)
        };
        let end = Instant::now() + limit;
        while let Some(child) = child.as_mut() {
            // In this order, since it may report and then be closed.
            let ended = !matches!(child.try_wait(), Ok(None));
            if started() {
                return true;
            }
            if ended || Instant::now() > end {
                return false;
            }
            sleep(Duration::from_millis(100));
        }
        false
    }
}

/// Keeps the input of the helper open.
static HELPER: Mutex<Option<Child>> = Mutex::new(None);

/// Whether a folder holds the app and nothing else. Someone may have put it
/// among their own files, which an update must never touch.
fn belongs(root: &Path) -> bool {
    let is_folder = root.symlink_metadata().is_ok_and(|m| m.is_dir());
    if !is_folder || !root.join(PROGRAM).is_file() {
        return false;
    }
    if cfg!(target_os = "macos") {
        // An app is one folder that only its own files are in.
        return root.extension() == Some(OsStr::new("app"));
    }
    let known = |name: &OsStr| {
        let name = name.to_string_lossy();
        name == PROGRAM
            || name == "data"
            || (cfg!(windows) && name.to_lowercase().ends_with(".dll"))
            || (!cfg!(windows) && name == "lib")
    };
    let entries = fs::read_dir(root);
    entries.is_ok_and(|mut all| all.all(|e| e.is_ok_and(|e| known(&e.file_name()))))
}

/// What a program says about itself.
fn description(version: &str) -> String {
    format!("sharelink {version} {SYSTEM}")
}

/// Only this user can look into it.
fn private_folder(path: &Path) -> IoResult<()> {
    #[cfg_attr(not(unix), expect(unused_mut))]
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(path)
}

#[cfg(unix)]
fn same_owner(a: &Path, b: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    let owner = |path: &Path| fs::metadata(path).map(|m| m.uid()).ok();
    owner(a).is_some() && owner(a) == owner(b)
}

#[cfg(not(unix))]
fn same_owner(_: &Path, _: &Path) -> bool {
    true
}

/// Every system has a program for this.
fn unpacker(archive: &Path, into: &Path) -> Command {
    let mut command;
    if cfg!(target_os = "macos") {
        // A normal zip program would break the links inside the app.
        command = Command::new("/usr/bin/ditto");
        command.args(["-x", "-k"]).arg(archive).arg(into);
    } else {
        // Windows' own tar reads zip files too. By its full path, so that no
        // other program of that name is started.
        command = Command::new(if cfg!(windows) {
            let windows = std::env::var_os("SystemRoot").unwrap_or_else(|| r"C:\Windows".into());
            Path::new(&windows).join(r"System32\tar.exe")
        } else {
            "tar".into()
        });
        command.arg("-xf").arg(archive).arg("-C").arg(into);
    }
    without_window(&mut command);
    command
}

/// Windows would open a console for a program that has none.
fn without_window(command: &mut Command) -> &mut Command {
    #[cfg(windows)]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        std::os::windows::process::CommandExt::creation_flags(command, CREATE_NO_WINDOW);
    }
    command
}

/// It goes on when this program ends, also if a terminal is closed.
fn detached(command: &mut Command) -> &mut Command {
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(command, 0);
    without_window(command).stderr(Stdio::null())
}

/// `None` if it does not answer, for example because it is for another system.
fn ask_version(program: &Path, folder: &Path) -> Option<String> {
    let mut command = Command::new(program);
    command.arg(ASK_VERSION).current_dir(folder);
    command.stdin(Stdio::null()).stdout(Stdio::piped());
    let mut child = detached(&mut command).spawn().ok()?;
    let line = child.stdout.take().and_then(first_line);
    // It has said all it has to say. One that hangs must not stay.
    let _ = child.kill();
    let _ = child.wait();
    line
}

/// The first line that a program writes, if it does so within 30 seconds.
fn first_line(from: impl Read + Send + 'static) -> Option<String> {
    let (send, receive) = channel();
    std::thread::spawn(move || {
        let mut line = String::new();
        let read = BufReader::new(from.take(200)).read_line(&mut line);
        let _ = send.send(read.map(|_| line));
    });
    let line = receive.recv_timeout(Duration::from_secs(30)).ok()?.ok()?;
    Some(line.trim_end().to_owned())
}

/// Waits until the program that started this one has ended.
fn input_ends(limit: Duration) -> bool {
    let (send, receive) = channel();
    std::thread::spawn(move || {
        let _ = std::io::copy(&mut std::io::stdin(), &mut std::io::sink());
        let _ = send.send(());
    });
    receive.recv_timeout(limit).is_ok()
}

fn rename(from: &Path, to: &Path, limit: Duration) -> IoResult<()> {
    let end = Instant::now() + limit;
    loop {
        match fs::rename(from, to) {
            Err(_) if cfg!(windows) && Instant::now() < end => {
                sleep(Duration::from_millis(200));
            }
            result => return result,
        }
    }
}

/// Starts the app. With `watched`, the child ends when the app does.
fn start(root: &Path, watched: bool) -> IoResult<Child> {
    let program = root.join(PROGRAM);
    let run = |command: &mut Command| {
        command.current_dir(root.parent().unwrap_or(root));
        command.stdin(Stdio::null()).stdout(Stdio::null());
        detached(command).spawn()
    };
    if cfg!(target_os = "macos") {
        // Like a double click, so that macOS asks this app for its permissions
        // and not the helper.
        let mut open = Command::new("/usr/bin/open");
        open.arg("-n");
        if watched {
            open.arg("-W");
        }
        let mut child = run(open.arg(root))?;
        if watched || child.wait()?.success() {
            return Ok(child);
        }
    }
    run(&mut Command::new(program))
}

/// Ends the app on macOS, where only the system knows its process. Elsewhere,
/// it is the child that has ended already.
fn stop_all(root: &Path) {
    if !cfg!(target_os = "macos") {
        return;
    }
    let program = root.join(PROGRAM);
    let mut pattern = String::from("^");
    for c in program.to_string_lossy().chars() {
        if !c.is_alphanumeric() && !"/ _-".contains(c) {
            pattern.push('\\');
        }
        pattern.push(c);
    }
    let mut command = Command::new("/usr/bin/pkill");
    let _ = command.args(["-9", "-f", &pattern]).status();
    // Until the system has noticed.
    sleep(Duration::from_millis(500));
}

/// For the first lines of the app, before it opens a window. If the arguments
/// ask for something in this file, does it and returns the code to end with.
pub fn update_tool(arguments: impl IntoIterator<Item = OsString>) -> Option<i32> {
    run_tool(arguments, sharelink_net::VERSION, Limits::default())
}

/// The same for tests, with their own version and patience.
pub fn run_tool(
    arguments: impl IntoIterator<Item = OsString>,
    version: &str,
    limits: Limits,
) -> Option<i32> {
    let mut arguments = arguments.into_iter().skip(1);
    let first = arguments.next()?;
    if first == ASK_VERSION {
        let mut out = std::io::stdout();
        let said = writeln!(out, "{}", description(version)).and_then(|()| out.flush());
        return Some(if said.is_ok() { 0 } else { 1 });
    }
    if first != FINISH_UPDATE {
        return None;
    }
    let (root, wanted) = (arguments.next(), arguments.next());
    let (Some(root), Some(wanted), None) = (root, wanted, arguments.next()) else {
        return Some(2);
    };
    let wanted = wanted.to_string_lossy();
    // It only finishes what an app has prepared, and does nothing otherwise.
    match Place::at(Path::new(&root)) {
        Ok(place) if belongs(&place.new_version()) => {
            Some(i32::from(!place.finish(&wanted, limits)))
        }
        _ => Some(2),
    }
}

/// What the update does on a computer, for `tests/install.rs`. The app goes
/// through `Engine`.
pub fn install_for_test(root: &Path, archive: &Path, version: &str) -> Result<()> {
    let version = Version::parse(version).ok_or("this is not a version")?;
    let place = Place::at(root)?;
    if !place.is_writable() {
        return Err("this folder cannot be changed".into());
    }
    place.unpack(archive, version)?;
    place.start_helper(version)
}
