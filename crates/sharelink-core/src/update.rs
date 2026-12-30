//! Tells whether there is a newer version. Never downloads or installs one:
//! `download.rs` and `install.rs` do that, once the user asks for it.
//! See `docs/SPEC.md`, section 9.6.

use crate::{SOURCE_URL, Store};
use reqwest::header::ACCEPT;
use reqwest::redirect::Policy;
use reqwest::{Client, ClientBuilder, StatusCode};
use rustls::{ClientConfig, RootCertStore};
use serde_json::Value;
use std::fmt;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::Duration;

const LATEST: &str = "https://api.github.com/repos/infrahomeserver-max/sharelink/releases/latest";
const INTERVAL_SECS: u64 = 24 * 3600;
const TIME_LIMIT: Duration = Duration::from_secs(20);
const MAX_ANSWER: usize = 1024 * 1024;

type Result<T> = std::result::Result<T, String>;

/// A plain version, without anything after the three numbers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct Version([u32; 3]);

impl Version {
    pub(crate) fn parse(text: &str) -> Option<Self> {
        let mut parts = text.split('.');
        let mut next = || {
            let part = parts.next()?;
            // Only one way to write each version, since it becomes a link.
            let plain = part.bytes().all(|b| b.is_ascii_digit());
            let padded = part.len() > 1 && part.starts_with('0');
            (plain && !padded).then(|| part.parse().ok())?
        };
        let version = Self([next()?, next()?, next()?]);
        parts.next().is_none().then_some(version)
    }

    /// The one that runs. A test build counts as the release it is based on.
    fn installed() -> Option<Self> {
        Self::parse(sharelink_net::VERSION.split('-').next()?)
    }
}

impl fmt::Display for Version {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        let [major, minor, patch] = self.0;
        write!(f, "{major}.{minor}.{patch}")
    }
}

/// What is kept on disk about updates.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct UpdateState {
    pub automatic: bool,
    /// The user was told about the automatic check, and could turn it off.
    pub told: bool,
    /// When a check last began, in seconds since 1970.
    pub checked: Option<u64>,
    /// The newest release that a check has found.
    pub found: Option<Version>,
}

impl Default for UpdateState {
    fn default() -> Self {
        Self {
            automatic: true,
            told: false,
            checked: None,
            found: None,
        }
    }
}

impl UpdateState {
    fn is_due(&self, now: u64) -> bool {
        // A check in the future comes from a clock that was wrong.
        let recent = |t: u64| t <= now && now - t < INTERVAL_SECS;
        self.automatic && self.told && !self.checked.is_some_and(recent)
    }

    pub(crate) fn shown(&self) -> Updates {
        self.compared_to(Version::installed())
    }

    /// The version to update to. Never one that is as old as this one or older.
    pub(crate) fn newer(&self) -> Option<Version> {
        self.newer_than(Version::installed())
    }

    fn newer_than(&self, installed: Option<Version>) -> Option<Version> {
        self.found.filter(|f| installed.is_some_and(|i| *f > i))
    }

    fn compared_to(&self, installed: Option<Version>) -> Updates {
        let newer = self.newer_than(installed);
        Updates {
            automatic: self.automatic,
            told: self.told,
            newer: newer.map(|v| v.to_string()),
        }
    }
}

/// What the app shows about updates.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Updates {
    /// Check once a day, when the app starts.
    pub automatic: bool,
    /// The user has answered the notice about the automatic check. Nothing is
    /// checked automatically before that.
    pub told: bool,
    /// A version that is newer than this one, such as `0.1.4`.
    pub newer: Option<String>,
}

/// Installs the newest version from a terminal, as in the README. Only shown to
/// the user, never run. Empty on Android.
pub const INSTALL_COMMAND: &str = if cfg!(windows) {
    "irm https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.ps1 | iex"
} else if cfg!(target_os = "android") {
    ""
} else {
    "curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/sharelink/main/install.sh | sh"
};

/// The page where the user can download a version.
pub fn release_page(version: &str) -> String {
    format!("{SOURCE_URL}/releases/tag/v{version}")
}

/// Checks for a newer version. An automatic check asks only if one is due, and
/// never if the user has turned it off. `answer` sends the request once it is
/// awaited, so dropping it sends nothing.
pub(crate) async fn check(
    store: &Mutex<Store>,
    now: u64,
    automatic: bool,
    answer: impl Future<Output = Result<Vec<u8>>>,
) -> Result<Updates> {
    {
        let store = lock(store);
        let mut state = store.update_state().map_err(|e| e.to_string())?;
        if automatic && !state.is_due(now) {
            return Ok(state.shown());
        }
        // Before the request, so that one that fails is not repeated at every
        // start. Without this note, nothing is asked.
        state.checked = Some(now);
        store.save_update_state(&state).map_err(|e| e.to_string())?;
    }
    let found = newest(&answer.await?)?;
    // The user may have changed the switch meanwhile.
    let store = lock(store);
    let mut state = store.update_state().map_err(|e| e.to_string())?;
    state.found = Some(found);
    store.save_update_state(&state).map_err(|e| e.to_string())?;
    Ok(state.shown())
}

/// The version in GitHub's description of the newest release.
fn newest(answer: &[u8]) -> Result<Version> {
    let version = || {
        let release: Value = serde_json::from_slice(answer).ok()?;
        // GitHub leaves out drafts and test releases here. If it ever does
        // not, they are still not offered.
        let is_not = |what| release.get(what) == Some(&Value::Bool(false));
        if !is_not("draft") || !is_not("prerelease") {
            return None;
        }
        Version::parse(release.get("tag_name")?.as_str()?.strip_prefix('v')?)
    };
    version().ok_or_else(|| "GitHub's answer was not understood".into())
}

pub(crate) async fn ask_github() -> Result<Vec<u8>> {
    ask(LATEST, true).await
}

async fn ask(url: &str, https_only: bool) -> Result<Vec<u8>> {
    let failed = |_| "GitHub cannot be reached".to_string();
    let client = client(https_only)?.timeout(TIME_LIMIT).build();
    let client = client.map_err(|e| e.to_string())?;
    let request = client
        .get(url)
        .header(ACCEPT, "application/vnd.github+json");
    let mut answer = request.send().await.map_err(failed)?;
    let status = answer.status();
    if status != StatusCode::OK {
        return Err(format!("GitHub answered with error {}", status.as_u16()));
    }
    let mut body = Vec::new();
    while let Some(part) = answer.chunk().await.map_err(failed)? {
        if body.len() + part.len() > MAX_ANSWER {
            return Err("GitHub's answer was too long".into());
        }
        body.extend_from_slice(&part);
    }
    Ok(body)
}

/// Follows no redirects. The caller sets the time limits.
pub(crate) fn client(https_only: bool) -> Result<ClientBuilder> {
    // The certificates come with the app, since asking Android for its own
    // needs more setup.
    let roots = RootCertStore {
        roots: webpki_roots::TLS_SERVER_ROOTS.to_vec(),
    };
    let tls = ClientConfig::builder_with_provider(sharelink_net::encryption())
        .with_safe_default_protocol_versions()
        .map_err(|e| e.to_string())?
        .with_root_certificates(roots)
        .with_no_client_auth();
    // GitHub refuses requests without a name.
    Ok(Client::builder()
        .user_agent("Sharelink")
        .tls_backend_preconfigured(tls)
        .https_only(https_only)
        // The approved hosts only.
        .redirect(Policy::none()))
}

fn lock(store: &Mutex<Store>) -> MutexGuard<'_, Store> {
    store.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::Cell;
    use std::io::{Read, Write};
    use std::net::{TcpListener, TcpStream};
    use std::path::PathBuf;

    const NOW: u64 = 1_800_000_000;
    const DAY: u64 = 24 * 3600;

    struct Folder(PathBuf);

    impl Folder {
        fn new(name: &str) -> (Self, Mutex<Store>) {
            let name = format!("sharelink-update-{name}-{}", std::process::id());
            let folder = Self(std::env::temp_dir().join(name));
            let store = Mutex::new(Store::open(&folder.0).unwrap());
            (folder, store)
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn version(text: &str) -> Version {
        Version::parse(text).unwrap()
    }

    fn release(tag: &str) -> Vec<u8> {
        format!(r#"{{"tag_name":"{tag}","draft":false,"prerelease":false,"id":1}}"#).into()
    }

    /// The user has seen the notice, and left the automatic check on.
    fn agreed() -> UpdateState {
        UpdateState {
            told: true,
            ..UpdateState::default()
        }
    }

    fn save(store: &Mutex<Store>, state: UpdateState) {
        lock(store).save_update_state(&state).unwrap();
    }

    /// Runs a check, and tells whether it has sent a request.
    async fn run(
        store: &Mutex<Store>,
        now: u64,
        automatic: bool,
        answer: Result<Vec<u8>>,
    ) -> (bool, Result<Updates>) {
        let asked = Cell::new(false);
        let request = async {
            asked.set(true);
            answer
        };
        let result = check(store, now, automatic, request).await;
        (asked.get(), result)
    }

    #[test]
    fn versions_are_compared_by_number() {
        assert!(version("0.1.10") > version("0.1.9"));
        assert!(version("0.2.0") > version("0.1.10"));
        assert!(version("1.0.0") > version("0.99.99"));
        assert_eq!(version("0.1.3"), version("0.1.3"));
        assert_eq!(version("0.1.10").to_string(), "0.1.10");
    }

    #[test]
    fn only_plain_versions_are_read() {
        for bad in [
            "",
            "1",
            "1.2",
            "1.2.3.4",
            "v1.2.3",
            "1.2.3-rc.1",
            "1.2.3+4",
            "1.2.",
            ".1.2",
            "1..2",
            "+1.2.3",
            "-1.2.3",
            " 1.2.3",
            "1.2.3\n",
            "01.2.3",
            "1.2.99999999999999999999",
            "1.2.x",
            "1.2.٣",
        ] {
            assert_eq!(Version::parse(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn this_version_can_be_compared() {
        assert!(Version::installed().is_some());
    }

    #[test]
    fn only_a_newer_version_is_shown() {
        let newer = |found, installed| {
            let state = UpdateState {
                found: Some(version(found)),
                ..agreed()
            };
            state.compared_to(Version::parse(installed)).newer
        };
        assert_eq!(newer("0.1.10", "0.1.9").as_deref(), Some("0.1.10"));
        assert_eq!(newer("0.1.9", "0.1.9"), None, "already installed");
        assert_eq!(newer("0.1.9", "0.1.10"), None);
        assert_eq!(agreed().compared_to(Version::parse("0.1.9")).newer, None);
    }

    #[test]
    fn the_newest_release_is_read() {
        assert_eq!(newest(&release("v0.1.4")), Ok(version("0.1.4")));
    }

    #[test]
    fn test_releases_and_bad_answers_are_never_offered() {
        let deep = "[".repeat(100_000);
        for bad in [
            r#"{"tag_name":"v9.0.0","draft":false,"prerelease":true}"#,
            r#"{"tag_name":"v9.0.0","draft":true,"prerelease":false}"#,
            // It must say that it is neither.
            r#"{"tag_name":"v9.0.0"}"#,
            r#"{"tag_name":"v9.0.0","draft":false}"#,
            r#"{"tag_name":"v9.0.0","draft":"false","prerelease":"false"}"#,
            r#"{"tag_name":"v9.0.0-rc.1","draft":false,"prerelease":false}"#,
            r#"{"tag_name":"9.0.0","draft":false,"prerelease":false}"#,
            r#"{"tag_name":"v9.0.0/../../x","draft":false,"prerelease":false}"#,
            r#"{"tag_name":9,"draft":false,"prerelease":false}"#,
            r#"{"draft":false,"prerelease":false}"#,
            r#"{"tag_name":"v9.0.0","draft":false,"prerelease":false"#,
            r#"[{"tag_name":"v9.0.0","draft":false,"prerelease":false}]"#,
            r#"{"message":"Not Found"}"#,
            "<html>Sign in to this Wi-Fi</html>",
            "null",
            "",
            &deep,
        ] {
            let start = &bad[..bad.len().min(80)];
            assert!(newest(bad.as_bytes()).is_err(), "{start}");
        }
        assert!(newest(&[0xff, 0xfe, 0]).is_err());
    }

    #[tokio::test]
    async fn an_automatic_check_runs_once_a_day() {
        let (_folder, store) = Folder::new("daily");
        save(&store, agreed());
        let at = async |now| run(&store, now, true, Ok(release("v0.0.1"))).await.0;
        assert!(at(NOW).await);
        assert!(!at(NOW).await);
        assert!(!at(NOW + DAY - 1).await);
        assert!(at(NOW + DAY).await);
        // The clock was wrong, and is right again.
        assert!(at(NOW - 400 * DAY).await);
        assert!(!at(NOW - 400 * DAY + 60).await);
    }

    #[tokio::test]
    async fn a_failed_check_counts_for_the_day_too() {
        let (_folder, store) = Folder::new("failed");
        save(&store, agreed());
        let (asked, result) = run(&store, NOW, true, Err("offline".into())).await;
        assert!(asked);
        assert_eq!(result, Err("offline".into()));
        assert!(!run(&store, NOW + 60, true, Ok(release("v9.0.0"))).await.0);
    }

    #[tokio::test]
    async fn nothing_is_asked_when_it_is_off() {
        let (_folder, store) = Folder::new("off");
        let off = UpdateState {
            automatic: false,
            ..agreed()
        };
        save(&store, off);
        for day in 0..3 {
            let (asked, result) = run(&store, NOW + day * DAY, true, Ok(release("v9.0.0"))).await;
            assert!(!asked);
            assert_eq!(result.unwrap().newer, None);
        }
        // The user can still ask.
        let (asked, result) = run(&store, NOW, false, Ok(release("v9.0.0"))).await;
        assert!(asked);
        let result = result.unwrap();
        assert_eq!(result.newer.as_deref(), Some("9.0.0"));
        assert!(!result.automatic, "it stays off");
    }

    #[tokio::test]
    async fn nothing_is_asked_before_the_user_was_told() {
        let (_folder, store) = Folder::new("told");
        assert!(!run(&store, NOW, true, Ok(release("v9.0.0"))).await.0);
        let state = lock(&store).update_state().unwrap();
        assert_eq!(state, UpdateState::default());
        assert!(state.automatic && !state.told);
    }

    #[tokio::test]
    async fn nothing_is_asked_if_the_choice_cannot_be_read() {
        let (folder, store) = Folder::new("unreadable");
        // Reading a folder like a file fails.
        std::fs::create_dir(folder.0.join("updates")).unwrap();
        let (asked, result) = run(&store, NOW, true, Ok(release("v9.0.0"))).await;
        assert!(!asked);
        assert!(result.is_err());
    }

    #[tokio::test]
    async fn a_bad_answer_keeps_what_was_known() {
        let (_folder, store) = Folder::new("bad");
        save(&store, agreed());
        run(&store, NOW, false, Ok(release("v9.0.0")))
            .await
            .1
            .unwrap();
        let (_, result) = run(&store, NOW, false, Ok(b"<html>".to_vec())).await;
        assert!(result.is_err());
        let state = lock(&store).update_state().unwrap();
        assert_eq!(state.found, Some(version("9.0.0")));
    }

    #[tokio::test]
    async fn turning_it_off_during_a_check_is_kept() {
        let (_folder, store) = Folder::new("race");
        save(&store, agreed());
        let request = async {
            let mut state = lock(&store).update_state().unwrap();
            state.automatic = false;
            save(&store, state);
            Ok(release("v9.0.0"))
        };
        let result = check(&store, NOW, true, request).await.unwrap();
        assert!(!result.automatic);
        assert!(!lock(&store).update_state().unwrap().automatic);
    }

    #[test]
    fn the_state_is_kept_and_damage_turns_nothing_on() {
        let (folder, store) = Folder::new("state");
        let state = UpdateState {
            automatic: false,
            told: true,
            checked: Some(NOW),
            found: Some(version("0.1.10")),
        };
        save(&store, state);
        assert_eq!(lock(&store).update_state().unwrap(), state);
        for damaged in [&b"automatic\tn"[..], b"automatic\t\xff\ntold\tyes\n"] {
            std::fs::write(folder.0.join("updates"), damaged).unwrap();
            assert!(!lock(&store).update_state().unwrap().automatic);
        }
    }

    #[test]
    fn the_page_is_one_that_can_be_opened() {
        let page = release_page("0.1.4");
        assert_eq!(page, format!("{SOURCE_URL}/releases/tag/v0.1.4"));
        let repo = SOURCE_URL.strip_prefix("https://github.com/").unwrap();
        let api = format!("https://api.github.com/repos/{repo}/releases/latest");
        assert_eq!(LATEST, api);
    }

    /// Answers one request, and returns it with what `ask` made of the answer.
    async fn served(answer: Vec<u8>) -> (String, Result<Vec<u8>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let url = format!("http://{addr}/latest");
        let server = std::thread::spawn(move || {
            let (mut conn, _) = listener.accept().unwrap();
            let mut request = Vec::new();
            let mut part = [0; 1024];
            while !request.ends_with(b"\r\n\r\n") {
                let n = conn.read(&mut part).unwrap();
                assert!(n > 0, "the request ended early");
                request.extend_from_slice(&part[..n]);
            }
            // It may hang up before it has everything.
            let _ = conn.write_all(&answer);
            String::from_utf8(request).unwrap()
        });
        let result = ask(&url, false).await;
        // If nothing was asked, the server still waits. This ends it.
        let _ = TcpStream::connect(addr);
        (server.join().unwrap(), result)
    }

    fn http(status: &str, body: &[u8]) -> Vec<u8> {
        let length = body.len();
        let head = format!("HTTP/1.1 {status}\r\ncontent-length: {length}\r\n\r\n");
        [head.as_bytes(), body].concat()
    }

    #[tokio::test]
    async fn the_request_says_nothing_about_the_device() {
        let (request, answer) = served(http("200 OK", b"hello")).await;
        assert_eq!(answer.unwrap(), b"hello");
        let mut lines: Vec<String> = request.lines().map(str::to_lowercase).collect();
        lines.retain(|l| !l.is_empty() && !l.starts_with("host: "));
        lines.sort();
        let expected = [
            "accept: application/vnd.github+json",
            "get /latest http/1.1",
            "user-agent: sharelink",
        ];
        assert_eq!(lines, expected);
    }

    #[tokio::test]
    async fn other_answers_are_errors() {
        for status in ["404 Not Found", "403 Forbidden", "500 Oops"] {
            let (_, answer) = served(http(status, &release("v9.0.0"))).await;
            let code = &status[..3];
            assert!(answer.unwrap_err().contains(code), "{status}");
        }
        assert!(served(b"nonsense\r\n\r\n".to_vec()).await.1.is_err());
    }

    /// Only the approved host is ever contacted.
    #[tokio::test]
    async fn an_answer_cannot_lead_to_another_host() {
        let other = TcpListener::bind("127.0.0.1:0").unwrap();
        other.set_nonblocking(true).unwrap();
        let to = other.local_addr().unwrap();
        let moved =
            format!("HTTP/1.1 302 Found\r\nlocation: http://{to}/\r\ncontent-length: 0\r\n\r\n");
        let (_, answer) = served(moved.into()).await;
        assert!(answer.unwrap_err().contains("302"));
        assert!(other.accept().is_err(), "it followed");
    }

    #[tokio::test]
    async fn a_huge_answer_is_refused() {
        let (_, answer) = served(http("200 OK", &vec![b' '; MAX_ANSWER + 1])).await;
        assert!(answer.unwrap_err().contains("too long"));
        let (_, answer) = served(http("200 OK", &vec![b' '; MAX_ANSWER])).await;
        assert_eq!(answer.unwrap().len(), MAX_ANSWER);
    }

    #[tokio::test]
    async fn only_encrypted_connections_are_used() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let url = format!("http://{}/", listener.local_addr().unwrap());
        assert!(ask(&url, true).await.is_err());
        assert!(listener.accept().is_err(), "it connected");
    }

    /// Asks the real server. By hand only, since tests must not depend on it:
    /// `cargo test -p sharelink-core --lib -- --ignored github`
    #[tokio::test]
    #[ignore = "asks api.github.com"]
    async fn github_answers() {
        let found = newest(&ask_github().await.unwrap()).unwrap();
        assert!(found >= version("0.1.2"), "{found}");
    }
}
