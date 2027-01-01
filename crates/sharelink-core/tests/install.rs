//! Replaces an app with a new version, with real programs and folders on the
//! system that the test runs on.
//!
//! This program plays all parts itself: the test, the app in its old and new
//! version, and the helper. So it has no test harness. What a copy of it does as
//! an app is in the file `data/acts` next to it: a version and a word.
#![allow(clippy::unwrap_used)]

use sharelink_core::{Limits, Place, install_for_test, run_tool};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::thread::sleep;
use std::time::{Duration, Instant};

const MAC: bool = cfg!(target_os = "macos");
const TOP: &str = if MAC {
    "sharelink_app.app"
} else {
    "sharelink-app"
};
const PROGRAM: &str = if MAC {
    "Contents/MacOS/sharelink_app"
} else if cfg!(windows) {
    "sharelink_app.exe"
} else {
    "sharelink_app"
};
const DATA: &str = if MAC {
    "Contents/Resources/data"
} else {
    "data"
};

const LIMITS: Limits = Limits {
    close: Duration::from_secs(20),
    rename: Duration::from_secs(5),
    start: Duration::from_secs(8),
};

/// The tests run at the same time. A program that is started has the open files
/// of all of them for a moment, and Linux runs no program that is still open for
/// writing ("Text file busy"). So nothing starts while a program is copied.
static COPY_OR_START: Mutex<()> = Mutex::new(());

fn alone() -> MutexGuard<'static, ()> {
    // It guards no data, so a test that failed meanwhile does no harm.
    COPY_OR_START.lock().unwrap_or_else(PoisonError::into_inner)
}

fn start(command: &mut Command) -> Child {
    let _alone = alone();
    command.spawn().unwrap()
}

/// The folder of the app that runs, if this copy is one.
fn own_root() -> Option<PathBuf> {
    let program = std::env::current_exe().ok()?;
    let depth = Path::new(PROGRAM).components().count();
    let root = program.ancestors().nth(depth)?;
    root.join(DATA)
        .join("acts")
        .is_file()
        .then(|| root.to_owned())
}

fn acts(root: &Path) -> (String, String) {
    let text = fs::read_to_string(root.join(DATA).join("acts")).unwrap();
    let (version, word) = text.trim().split_once(' ').unwrap();
    (version.into(), word.into())
}

fn log(root: &Path, line: &str) {
    use std::io::Write;
    let path = root.parent().unwrap().join("log");
    let mut file = fs::File::options()
        .create(true)
        .append(true)
        .open(path)
        .unwrap();
    writeln!(file, "{line}").unwrap();
}

/// What a copy does that is started like an app.
fn run_app(root: &Path) {
    let (version, word) = acts(root);
    log(root, &format!("{version} starts"));
    match word.as_str() {
        "crashes" => std::process::exit(3),
        "hangs" => sleep(Duration::from_secs(60)),
        // Unpacks the update beside it, starts the helper and closes.
        "updates" => {
            let place = Place::at(root).unwrap();
            if let Some(why) = place.report_start(&version) {
                log(root, &format!("{version} is back: {why}"));
                return;
            }
            let archive = root.parent().unwrap().join("download");
            match install_for_test(root, &archive, "9.0.1") {
                Ok(()) => log(root, &format!("{version} closes")),
                Err(e) => log(root, &format!("{version} stays: {e}")),
            }
        }
        _ => {
            let failed = Place::at(root).unwrap().report_start(&version);
            assert_eq!(failed, None);
            // Long enough for the helper to see it running.
            sleep(Duration::from_secs(1));
            log(root, &format!("{version} works"));
        }
    }
}

struct Folder(PathBuf);

impl Folder {
    fn new(name: &str) -> Self {
        let name = format!("sharelink install {name} {}", std::process::id());
        let folder = std::env::temp_dir().join(name);
        let _ = fs::remove_dir_all(&folder);
        fs::create_dir(&folder).unwrap();
        // macOS has a link in the path of its temporary folder.
        let folder = if cfg!(windows) {
            folder
        } else {
            folder.canonicalize().unwrap()
        };
        Self(folder)
    }

    /// Makes an app that is a copy of this program.
    fn app(&self, parent: &str, version: &str, word: &str) -> PathBuf {
        let root = self.0.join(parent).join(TOP);
        fs::create_dir_all(root.join(PROGRAM).parent().unwrap()).unwrap();
        fs::create_dir_all(root.join(DATA)).unwrap();
        {
            let _alone = alone();
            fs::copy(std::env::current_exe().unwrap(), root.join(PROGRAM)).unwrap();
        }
        fs::write(root.join(DATA).join("acts"), format!("{version} {word}")).unwrap();
        if MAC {
            let plist = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict>\
                <key>CFBundleExecutable</key><string>sharelink_app</string>\
                <key>CFBundleIdentifier</key><string>dev.sharelink.test</string>\
                <key>CFBundlePackageType</key><string>APPL</string>\
                <key>LSBackgroundOnly</key><true/></dict></plist>\n";
            fs::write(root.join("Contents/Info.plist"), plist).unwrap();
        }
        root
    }

    /// Packs an app like a release does.
    fn pack(&self, parent: &str) {
        let archive = self.0.join("download");
        let from = self.0.join(parent);
        let mut command = if MAC {
            let mut command = Command::new("ditto");
            command.args(["-c", "-k", "--keepParent", TOP]).arg(archive);
            command
        } else if cfg!(windows) {
            let windows = std::env::var_os("SystemRoot").unwrap();
            let tar = Path::new(&windows).join(r"System32\tar.exe");
            let mut command = Command::new(tar);
            command.args(["--format", "zip", "-cf"]).arg(archive);
            command.arg(TOP);
            command
        } else {
            let mut command = Command::new("tar");
            command.arg("-czf").arg(archive).arg(TOP);
            command
        };
        let mut packing = start(command.current_dir(from));
        assert!(packing.wait().unwrap().success());
    }

    fn log(&self) -> String {
        fs::read_to_string(self.0.join("log")).unwrap_or_default()
    }

    /// Starts the installed app, and waits until the log has this line.
    fn run_until(&self, root: &Path, line: &str) {
        let mut command = Command::new(root.join(PROGRAM));
        let mut child = start(command.stdin(Stdio::null()).current_dir(&self.0));
        child.wait().unwrap();
        self.wait_for(line);
    }

    fn wait_for(&self, line: &str) {
        let end = Instant::now() + Duration::from_secs(40);
        while !self.log().lines().any(|l| l.starts_with(line)) {
            assert!(
                Instant::now() < end,
                "\"{line}\" is not in:\n{}",
                self.log()
            );
            sleep(Duration::from_millis(100));
        }
    }

    /// Nothing is left beside the app, except what Windows still holds.
    fn is_clean(&self, root: &Path) {
        let work = root.parent().unwrap().join(".sharelink-update");
        let end = Instant::now() + Duration::from_secs(10);
        while work.exists() && Instant::now() < end {
            if cfg!(windows) {
                // The next start does it, once the helper is gone.
                Place::at(root).unwrap().report_start("later");
            }
            sleep(Duration::from_millis(200));
        }
        assert!(!work.exists(), "something is left over");
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn a_good_update() {
    let folder = Folder::new("good");
    let root = folder.app("", "9.0.0", "updates");
    folder.app("new", "9.0.1", "works");
    folder.pack("new");
    folder.run_until(&root, "9.0.1 works");
    assert_eq!(
        folder.log(),
        "9.0.0 starts\n9.0.0 closes\n9.0.1 starts\n9.0.1 works\n"
    );
    assert_eq!(acts(&root).0, "9.0.1");
    // At once, also on Windows, where the helper's own files stay for longer.
    let old = folder.0.join(".sharelink-update/old");
    let end = Instant::now() + Duration::from_secs(10);
    while old.exists() && Instant::now() < end {
        sleep(Duration::from_millis(100));
    }
    assert!(!old.exists(), "the old version is left over");
    folder.is_clean(&root);
}

fn a_version_that_does_not_start(word: &str) {
    let folder = Folder::new(word);
    let root = folder.app("", "9.0.0", "updates");
    folder.app("new", "9.0.1", word);
    folder.pack("new");
    folder.run_until(&root, "9.0.0 is back");
    assert_eq!(
        folder.log(),
        "9.0.0 starts\n9.0.0 closes\n9.0.1 starts\n9.0.0 starts\n\
         9.0.0 is back: the new version did not start\n"
    );
    assert_eq!(acts(&root).0, "9.0.0");
    folder.is_clean(&root);
}

/// The new version disappears after it was checked, so that only the first of
/// the two renames works.
fn a_swap_that_fails() {
    let folder = Folder::new("swap");
    let root = folder.app("", "9.0.0", "waits");
    folder.app("new", "9.0.1", "works");
    folder.pack("new");
    let mut helper = {
        // By hand, since the helper must not end with this test.
        let work = folder.0.join(".sharelink-update");
        fs::create_dir_all(work.join("new")).unwrap();
        fs::rename(folder.0.join("new").join(TOP), work.join("new").join(TOP)).unwrap();
        let helper = folder.app("helper", "9.0.1", "helps");
        start(
            Command::new(helper.join(PROGRAM))
                .arg("--sharelink-finish-update")
                .args([root.as_os_str(), "9.0.1".as_ref()])
                .current_dir(&folder.0)
                .stdin(Stdio::piped())
                .stdout(Stdio::piped()),
        )
    };
    let mut first = String::new();
    let mut out = std::io::BufReader::new(helper.stdout.take().unwrap());
    std::io::BufRead::read_line(&mut out, &mut first).unwrap();
    assert_eq!(first.trim(), "busy");
    fs::remove_dir_all(folder.0.join(".sharelink-update/new")).unwrap();
    drop(helper.stdin.take());
    assert!(!helper.wait().unwrap().success());
    folder.wait_for("9.0.0 starts");
    let failed = fs::read_to_string(folder.0.join(".sharelink-update/failed"));
    // The old version may have read and deleted it already.
    if let Ok(failed) = failed {
        assert!(failed.contains("could not be put in place"), "{failed}");
    }
    assert_eq!(acts(&root).0, "9.0.0");
}

/// The app is still open, so nothing may change.
fn an_app_that_does_not_close() {
    let folder = Folder::new("open");
    let root = folder.app("", "9.0.0", "waits");
    let work = folder.0.join(".sharelink-update");
    fs::create_dir_all(work.join("new")).unwrap();
    let new = folder.app("new", "9.0.1", "works");
    fs::rename(new, work.join("new").join(TOP)).unwrap();
    let helper = folder.app("helper", "9.0.1", "impatient");
    let mut helper = start(
        Command::new(helper.join(PROGRAM))
            .arg("--sharelink-finish-update")
            .args([root.as_os_str(), "9.0.1".as_ref()])
            .stdin(Stdio::piped())
            .stdout(Stdio::null()),
    );
    let open = helper.stdin.take();
    assert!(!helper.wait().unwrap().success());
    drop(open);
    assert_eq!(acts(&root).0, "9.0.0");
    assert_eq!(folder.log(), "");
    folder.is_clean(&root);
}

fn wrong_downloads_change_nothing() {
    let folder = Folder::new("wrong");
    let root = folder.app("", "9.0.0", "works");
    let refused = |why: &str| {
        // Starts and copies programs by itself.
        let result = {
            let _alone = alone();
            install_for_test(&root, &folder.0.join("download"), "9.0.1")
        };
        let error = result.unwrap_err();
        assert!(error.contains(why), "{error}");
        assert!(!folder.0.join(".sharelink-update").exists());
        assert_eq!(acts(&root).0, "9.0.0");
    };
    fs::write(folder.0.join("download"), b"no archive").unwrap();
    refused("could not be unpacked");

    // Another version than the promised one, also an older one.
    for (i, version) in ["9.0.2", "8.0.0", "9.0.1-dev"].into_iter().enumerate() {
        folder.app(&format!("other{i}"), version, "works");
        folder.pack(&format!("other{i}"));
        refused("not Sharelink 9.0.1 for this system");
    }

    // For another system: its program has another format.
    let other = folder.app("system", "9.0.1", "works");
    fs::write(other.join(PROGRAM), b"\x00\x01made for something else").unwrap();
    folder.pack("system");
    refused("not Sharelink 9.0.1 for this system");

    // Something else in it.
    if !MAC {
        let other = folder.app("more", "9.0.1", "works");
        fs::write(other.join("surprise.txt"), b"x").unwrap();
        folder.pack("more");
        refused("not Sharelink 9.0.1 for this system");
    }
}

fn a_folder_with_other_files_is_left_alone() {
    if MAC {
        return; // An app is always a folder of its own there.
    }
    let folder = Folder::new("shared");
    let root = folder.app("", "9.0.0", "works");
    assert!(Place::at(&root).is_ok());
    fs::write(root.join("holiday.jpg"), b"x").unwrap();
    assert!(Place::at(&root).is_err());
    assert!(Place::at(&folder.0).is_err());
    assert!(Place::at(Path::new(TOP)).is_err());
    fs::remove_file(root.join("holiday.jpg")).unwrap();

    // The helper does nothing without a prepared update.
    let run = |arguments: &[&str]| {
        let program = root.join(PROGRAM);
        let mut command = Command::new(program);
        let mut child = start(command.args(arguments).stdin(Stdio::null()));
        child.wait().unwrap().code()
    };
    let path = root.to_str().unwrap();
    assert_eq!(run(&["--sharelink-finish-update"]), Some(2));
    assert_eq!(run(&["--sharelink-finish-update", path, "9.0.1"]), Some(2));
    assert_eq!(run(&["--sharelink-finish-update", "/", "9.0.1"]), Some(2));
    assert_eq!(acts(&root).0, "9.0.0");
}

fn main() {
    let root = own_root();
    // On Windows, the helper has only the program and its libraries, and so no
    // file that says what it is. Like the real one, it does not need to know.
    let (version, word) = root.as_deref().map(acts).unwrap_or_default();
    let mut limits = LIMITS;
    if word == "impatient" {
        limits.close = Duration::from_secs(1);
    }
    if let Some(code) = run_tool(std::env::args_os(), &version, limits) {
        std::process::exit(code);
    }
    if let Some(root) = root {
        return run_app(&root);
    }
    // Only this one test program, so a filter for others means nothing to do.
    let mut arguments = std::env::args().skip(1);
    if arguments.any(|a| a == "--list" || !a.starts_with('-')) {
        return;
    }
    let tests: [(&str, fn()); 7] = [
        ("a good update", a_good_update),
        ("a version that crashes", || {
            a_version_that_does_not_start("crashes");
        }),
        ("a version that hangs", || {
            a_version_that_does_not_start("hangs");
        }),
        ("a swap that fails", a_swap_that_fails),
        ("an app that does not close", an_app_that_does_not_close),
        (
            "wrong downloads change nothing",
            wrong_downloads_change_nothing,
        ),
        (
            "a folder with other files is left alone",
            a_folder_with_other_files_is_left_alone,
        ),
    ];
    let mut failed = 0;
    std::thread::scope(|scope| {
        let running: Vec<_> = tests
            .iter()
            .map(|(name, test)| (name, scope.spawn(*test)))
            .collect();
        for (name, test) in running {
            let good = test.join().is_ok();
            println!("test {name} ... {}", if good { "ok" } else { "FAILED" });
            failed += usize::from(!good);
        }
    });
    let passed = tests.len() - failed;
    let word = if failed == 0 { "ok" } else { "FAILED" };
    println!("\ntest result: {word}. {passed} passed; {failed} failed");
    std::process::exit(i32::from(failed > 0));
}
