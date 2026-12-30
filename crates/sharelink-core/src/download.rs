//! Downloads one file of a release, once the user has asked for the update.
//! It continues after a break, and nothing is returned that does not match the
//! release's `SHA256SUMS`. See `docs/SPEC.md`, section 9.6.

use crate::SOURCE_URL;
use crate::update::{Version, client};
use reqwest::header::{CONTENT_RANGE, LOCATION, RANGE};
use reqwest::{Client, Response, StatusCode};
use sha2::{Digest, Sha256};
use std::fs::{self, File};
use std::io::{ErrorKind, Read};
use std::path::{Path, PathBuf};
use std::time::Duration;
use tokio::fs::OpenOptions;
use tokio::io::AsyncWriteExt;
use tokio::time::sleep;

/// Several times the size of today's files.
const LARGEST: u64 = 300_000_000;
const LARGEST_LIST: usize = 64 * 1024;
const CONNECT_LIMIT: Duration = Duration::from_secs(20);
/// Without a single byte.
const SILENCE_LIMIT: Duration = Duration::from_secs(30);

type Result<T> = std::result::Result<T, String>;

/// How the download runs.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UpdateStep {
    Download {
        done: u64,
        total: u64,
    },
    /// The connection was lost, and is tried again.
    Waiting,
    /// Everything arrived, and is compared and unpacked.
    Checking,
}

/// Where releases are.
pub(crate) struct Source {
    /// The tag and the name of the file follow.
    releases: String,
    /// Where GitHub sends every download. Nothing else is followed.
    storage: String,
    https_only: bool,
    /// Between attempts that bring nothing. It gives up after the last one.
    pauses: Vec<Duration>,
    free_space: fn(&Path) -> Option<u64>,
}

impl Source {
    pub(crate) fn github() -> Self {
        let seconds = [1, 2, 4, 8, 15, 15, 15, 15, 15, 15];
        let source = Self {
            releases: format!("{SOURCE_URL}/releases/download"),
            storage: "https://release-assets.githubusercontent.com/".into(),
            https_only: true,
            pauses: seconds.map(Duration::from_secs).to_vec(),
            free_space: sharelink_transfer::free_space,
        };
        match TEST_SERVER {
            Some(server) => Self {
                releases: server.into(),
                storage: "none".into(),
                https_only: false,
                ..source
            },
            None => source,
        }
    }

    /// Bytes that can still be written in a folder, if the system says so.
    pub(crate) fn check_space(&self, folder: &Path, needed: u64) -> Result<()> {
        match (self.free_space)(folder) {
            Some(free) if free < needed => Err(format!(
                "there is not enough free space. The update needs {} MB",
                needed.div_ceil(1_000_000)
            )),
            _ => Ok(()),
        }
    }
}

/// Only in builds made for tests, which `build.rs` tells apart. A release has no
/// way to get updates from anywhere else.
pub(crate) const TEST_SERVER: Option<&str> = option_env!("SHARELINK_TEST_SERVER");

/// Why an attempt ended.
enum Trouble {
    /// It may work the next time.
    Again(String),
    Stop(String),
}

use Trouble::{Again, Stop};

type Attempt<T> = std::result::Result<T, Trouble>;

/// Downloads a file of a version into `folder`, or continues with what is there.
/// `extra` is how much space is needed besides, in file sizes. Returns where it
/// is, once its checksum is right.
pub(crate) async fn download(
    source: &Source,
    folder: &Path,
    version: Version,
    file: &str,
    extra: u64,
    on_step: &(dyn Fn(UpdateStep) + Send + Sync),
) -> Result<PathBuf> {
    let written = |e: std::io::Error| match e.kind() {
        ErrorKind::StorageFull => "there is not enough free space".to_string(),
        _ => format!("the update could not be saved: {e}"),
    };
    let client = client(source.https_only)?
        .connect_timeout(CONNECT_LIMIT)
        .read_timeout(SILENCE_LIMIT)
        .build()
        .map_err(|e| e.to_string())?;
    let base = format!("{}/v{version}", source.releases);

    let mut waits = source.pauses.iter();
    let list = loop {
        match get_list(&client, source, &format!("{base}/SHA256SUMS")).await {
            Ok(list) => break list,
            Err(trouble) => pause(trouble, &mut waits, on_step).await?,
        }
    };
    let want = checksum_of(&list, file).ok_or("this version has no checksum for the file")?;

    fs::create_dir_all(folder).map_err(written)?;
    // The checksum is its name, so that parts of different files never mix.
    let part = folder.join(format!("{want}.part"));
    remove_others(folder, &part);

    let mut waits = source.pauses.iter();
    let mut have = match fs::symlink_metadata(&part) {
        Ok(found) if found.is_file() => found.len(),
        _ => 0,
    };
    if have > 0 && checksum(&part).await.is_ok_and(|sum| sum == want) {
        return Ok(part);
    }
    let url = format!("{base}/{file}");
    loop {
        let before = have;
        let attempt = continue_with(&client, source, &url, &part, &mut have, extra, on_step);
        match attempt.await {
            Ok(()) => break,
            Err(trouble) => {
                if have > before {
                    waits = source.pauses.iter();
                }
                pause(trouble, &mut waits, on_step).await?;
            }
        }
    }
    on_step(UpdateStep::Checking);
    if checksum(&part).await.map_err(written)? != want {
        let _ = fs::remove_file(&part);
        return Err("the file does not match its checksum. It was deleted, \
                    and nothing was installed"
            .into());
    }
    Ok(part)
}

/// Waits before the next attempt, or gives up.
async fn pause(
    trouble: Trouble,
    waits: &mut std::slice::Iter<'_, Duration>,
    on_step: &(dyn Fn(UpdateStep) + Send + Sync),
) -> Result<()> {
    let why = match trouble {
        Again(why) => why,
        Stop(why) => return Err(why),
    };
    let wait = waits.next().ok_or(why)?;
    on_step(UpdateStep::Waiting);
    sleep(*wait).await;
    Ok(())
}

/// Asks GitHub for a file from a certain byte on. GitHub's answer leads to its
/// storage, with an address that works only for a while. So each attempt has to
/// begin at GitHub.
async fn request(client: &Client, source: &Source, url: &str, from: u64) -> Attempt<Response> {
    let get = async |url: &str| {
        let mut request = client.get(url);
        if from > 0 {
            request = request.header(RANGE, format!("bytes={from}-"));
        }
        let answer = request.send().await;
        answer.map_err(|_| Again("GitHub cannot be reached".into()))
    };
    let mut answer = get(url).await?;
    if answer.status().is_redirection() {
        let to = answer.headers().get(LOCATION).and_then(|l| l.to_str().ok());
        // The slash at its end makes sure that this is the whole host name.
        let to = to.filter(|to| to.starts_with(&source.storage));
        let to = to.ok_or_else(|| Stop("GitHub sent the download to an unknown address".into()))?;
        answer = get(to).await?;
    }
    let status = answer.status();
    let error = format!("GitHub answered with error {}", status.as_u16());
    match status {
        StatusCode::OK | StatusCode::PARTIAL_CONTENT | StatusCode::RANGE_NOT_SATISFIABLE => {
            Ok(answer)
        }
        // The address in its storage may have expired.
        StatusCode::FORBIDDEN | StatusCode::REQUEST_TIMEOUT | StatusCode::TOO_MANY_REQUESTS => {
            Err(Again(error))
        }
        _ if status.is_server_error() => Err(Again(error)),
        _ => Err(Stop(error)),
    }
}

async fn get_list(client: &Client, source: &Source, url: &str) -> Attempt<Vec<u8>> {
    let mut answer = request(client, source, url, 0).await?;
    if answer.status() != StatusCode::OK {
        return Err(Stop("GitHub's answer was not understood".into()));
    }
    let mut list = Vec::new();
    while let Some(part) = answer.chunk().await.map_err(lost)? {
        if list.len() + part.len() > LARGEST_LIST {
            return Err(Stop("the list of checksums is too long".into()));
        }
        list.extend_from_slice(&part);
    }
    Ok(list)
}

fn lost(_: reqwest::Error) -> Trouble {
    Again("the connection was lost. What arrived is kept for the next time".into())
}

/// Adds to the file what is missing. `have` is always what it holds.
async fn continue_with(
    client: &Client,
    source: &Source,
    url: &str,
    path: &Path,
    have: &mut u64,
    extra: u64,
    on_step: &(dyn Fn(UpdateStep) + Send + Sync),
) -> Attempt<()> {
    let odd = || Stop("GitHub's answer was not understood".into());
    let failed = |e: std::io::Error| {
        Stop(match e.kind() {
            ErrorKind::StorageFull => "there is not enough free space".into(),
            _ => format!("the update could not be saved: {e}"),
        })
    };
    let mut answer = request(client, source, url, *have).await?;
    let total = match answer.status() {
        // It has another length than before, or cannot continue.
        StatusCode::RANGE_NOT_SATISFIABLE => {
            if *have == 0 {
                return Err(odd());
            }
            fs::remove_file(path).map_err(failed)?;
            *have = 0;
            return Err(Again("the download has to start again".into()));
        }
        StatusCode::PARTIAL_CONTENT => {
            let range = answer.headers().get(CONTENT_RANGE);
            let range = range.and_then(|r| r.to_str().ok());
            range.and_then(|r| total_of(r, *have)).ok_or_else(odd)?
        }
        // From the start, although not asked for.
        _ => {
            *have = 0;
            answer.content_length().ok_or_else(odd)?
        }
    };
    if total > LARGEST {
        return Err(Stop("the file is too large to be an update".into()));
    }
    let needed = (total - *have).saturating_add(total.saturating_mul(extra));
    let folder = path.parent().unwrap_or(path);
    source.check_space(folder, needed).map_err(Stop)?;

    let mut options = OpenOptions::new();
    options.create(true).write(true);
    if *have == 0 {
        options.truncate(true);
    } else {
        options.append(true);
    }
    let mut file = options.open(path).await.map_err(failed)?;
    on_step(UpdateStep::Download { done: *have, total });
    loop {
        let part = answer.chunk().await;
        let ended = !matches!(part, Ok(Some(_)));
        if let Ok(Some(part)) = &part {
            if *have + part.len() as u64 > total {
                return Err(odd());
            }
            file.write_all(part).await.map_err(failed)?;
        }
        if ended {
            // Before the next attempt looks at how much there is.
            file.flush().await.map_err(failed)?;
            file.sync_all().await.map_err(failed)?;
        }
        match part {
            Ok(Some(part)) => *have += part.len() as u64,
            Ok(None) if *have == total => return Ok(()),
            Ok(None) => return Err(Again("the connection was lost".into())),
            Err(e) => return Err(lost(e)),
        }
        on_step(UpdateStep::Download { done: *have, total });
    }
}

/// The full size in an answer such as `bytes 100-999/1000`, if it begins where
/// it should and goes to the end.
fn total_of(range: &str, from: u64) -> Option<u64> {
    let (range, total) = range.strip_prefix("bytes ")?.split_once('/')?;
    let (first, last) = range.split_once('-')?;
    let total: u64 = total.parse().ok()?;
    let fits = first.parse() == Ok(from) && last.parse::<u64>().ok()?.checked_add(1)? == total;
    (fits && from < total).then_some(total)
}

/// The checksum of a file, if the list has exactly one for it.
fn checksum_of(list: &[u8], file: &str) -> Option<String> {
    let list = std::str::from_utf8(list).ok()?;
    let mut found = list.lines().filter_map(|line| {
        let (sum, name) = line.split_once("  ")?;
        (name == file).then_some(sum)
    });
    let sum = found.next()?;
    let hex = |b: u8| b.is_ascii_digit() || (b'a'..=b'f').contains(&b);
    let good = sum.len() == 64 && sum.bytes().all(hex) && found.next().is_none();
    good.then(|| sum.to_owned())
}

async fn checksum(path: &Path) -> std::io::Result<String> {
    let path = path.to_owned();
    let read = move || {
        let mut file = File::open(path)?;
        let mut hasher = Sha256::new();
        let mut buffer = vec![0; 1 << 20];
        loop {
            match file.read(&mut buffer)? {
                0 => break,
                n => hasher.update(&buffer[..n]),
            }
        }
        let sum = hasher.finalize();
        Ok(sum.iter().map(|b| format!("{b:02x}")).collect())
    };
    tokio::task::spawn_blocking(read).await?
}

/// What is left of other versions.
fn remove_others(folder: &Path, keep: &Path) {
    let Ok(entries) = fs::read_dir(folder) else {
        return;
    };
    for path in entries.flatten().map(|e| e.path()) {
        if path != keep && path.extension().is_some_and(|e| e == "part") {
            let _ = fs::remove_file(path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::net::{TcpListener, TcpStream};
    use std::sync::{Arc, Mutex};

    const FILE: &str = "sharelink-app-linux.tar.gz";

    struct Folder(PathBuf);

    impl Folder {
        fn new(name: &str) -> Self {
            let name = format!("sharelink-download-{name}-{}", std::process::id());
            let folder = Self(std::env::temp_dir().join(name));
            let _ = fs::remove_dir_all(&folder.0);
            folder
        }

        fn files(&self) -> Vec<u64> {
            let entries = fs::read_dir(&self.0).into_iter().flatten().flatten();
            entries.map(|e| e.metadata().unwrap().len()).collect()
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn sum(data: &[u8]) -> String {
        let sum = Sha256::digest(data);
        sum.iter().map(|b| format!("{b:02x}")).collect()
    }

    fn data() -> Vec<u8> {
        (0..300_000_u32).flat_map(u32::to_le_bytes).collect()
    }

    fn version() -> Version {
        Version::parse("0.2.1").unwrap()
    }

    /// Like GitHub: the list and the file, over one redirect.
    struct Server {
        list: Vec<u8>,
        data: Vec<u8>,
        /// How many bytes of the file each connection brings before it breaks.
        /// After the last one, everything arrives.
        breaks: Vec<usize>,
        ranges: bool,
        /// Without the length of the file.
        endless: bool,
        /// Where it sends to, instead of its own storage.
        elsewhere: Option<String>,
        /// The first answers for the file, instead of it.
        errors: Vec<&'static str>,
    }

    impl Server {
        fn new(data: Vec<u8>) -> Self {
            Self {
                list: format!("{}  other\n{}  {FILE}\n", sum(b"x"), sum(&data)).into(),
                data,
                breaks: Vec::new(),
                ranges: true,
                endless: false,
                elsewhere: None,
                errors: Vec::new(),
            }
        }

        /// Returns the requests for the storage, once all of it is done.
        async fn run(self, folder: &Folder) -> (Vec<String>, Vec<UpdateStep>, Result<PathBuf>) {
            self.run_with(folder, |_| None).await
        }

        async fn run_with(
            self,
            folder: &Folder,
            free_space: fn(&Path) -> Option<u64>,
        ) -> (Vec<String>, Vec<UpdateStep>, Result<PathBuf>) {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            let addr = listener.local_addr().unwrap();
            let requests = Arc::new(Mutex::new(Vec::new()));
            let seen = requests.clone();
            let server = std::thread::spawn(move || self.serve(&listener, &seen));
            let source = Source {
                releases: format!("http://{addr}/github"),
                storage: format!("http://{addr}/storage/"),
                https_only: false,
                pauses: vec![Duration::from_millis(1); 3],
                free_space,
            };
            let steps = Mutex::new(Vec::new());
            let on_step = |step| steps.lock().unwrap().push(step);
            let result = download(&source, &folder.0, version(), FILE, 2, &on_step).await;
            // Not on this thread: a connection that was given up is closed only
            // while the runtime goes on, and the server writes until then.
            let end = move || {
                let mut end = TcpStream::connect(addr).unwrap();
                end.write_all(b"END\r\n\r\n").unwrap();
                server.join().unwrap();
            };
            tokio::task::spawn_blocking(end).await.unwrap();
            let requests = requests.lock().unwrap().clone();
            (requests, steps.into_inner().unwrap(), result)
        }

        fn serve(mut self, listener: &TcpListener, seen: &Mutex<Vec<String>>) {
            loop {
                let (mut conn, _) = listener.accept().unwrap();
                let mut request = Vec::new();
                let mut part = [0; 1024];
                while !request.ends_with(b"\r\n\r\n") {
                    match conn.read(&mut part) {
                        Ok(n) if n > 0 => request.extend_from_slice(&part[..n]),
                        _ => break,
                    }
                }
                let request = String::from_utf8(request).unwrap();
                if request.starts_with("END") {
                    return;
                }
                // It may hang up before it has everything.
                let _ = self.answer(&request, &mut conn, seen);
            }
        }

        fn answer(
            &mut self,
            request: &str,
            conn: &mut TcpStream,
            seen: &Mutex<Vec<String>>,
        ) -> std::io::Result<()> {
            let path = request.split(' ').nth(1).unwrap();
            let host = request.lines().find_map(|l| l.strip_prefix("host: "));
            let close = "connection: close\r\n";
            if let Some(rest) = path.strip_prefix("/github/v0.2.1/") {
                let own = format!("http://{}/storage/", host.unwrap());
                let to = self.elsewhere.as_ref().unwrap_or(&own);
                return write!(
                    conn,
                    "HTTP/1.1 302 Found\r\n{close}location: {to}{rest}\r\ncontent-length: 0\r\n\r\n"
                );
            }
            if path == "/storage/SHA256SUMS" {
                let length = self.list.len();
                write!(
                    conn,
                    "HTTP/1.1 200 OK\r\n{close}content-length: {length}\r\n\r\n"
                )?;
                return conn.write_all(&self.list);
            }
            assert_eq!(path, format!("/storage/{FILE}"));
            seen.lock().unwrap().push(request.to_owned());
            if !self.errors.is_empty() {
                let status = self.errors.remove(0);
                return write!(
                    conn,
                    "HTTP/1.1 {status}\r\n{close}content-length: 0\r\n\r\n"
                );
            }
            let range = request
                .lines()
                .find_map(|l| l.strip_prefix("range: bytes="));
            let from = range.map_or(0, |r| r.trim_end_matches('-').parse().unwrap());
            let all = self.data.len();
            let from = if self.ranges { from } else { 0 };
            if from >= all {
                return write!(conn, "HTTP/1.1 416 No\r\n{close}content-length: 0\r\n\r\n");
            }
            let left = &self.data[from..];
            let status = if from > 0 {
                format!("206 Part\r\ncontent-range: bytes {from}-{}/{all}", all - 1)
            } else {
                "200 OK".into()
            };
            if self.endless {
                write!(conn, "HTTP/1.1 {status}\r\n{close}\r\n")?;
                loop {
                    conn.write_all(left)?;
                }
            }
            let length = left.len();
            write!(
                conn,
                "HTTP/1.1 {status}\r\n{close}content-length: {length}\r\n\r\n"
            )?;
            let sent = if self.breaks.is_empty() {
                length
            } else {
                self.breaks.remove(0).min(length)
            };
            conn.write_all(&left[..sent])
        }
    }

    fn ranges(requests: &[String]) -> Vec<Option<&str>> {
        let mut all = Vec::new();
        for request in requests {
            let mut lines = request.lines();
            all.push(lines.find_map(|l| l.strip_prefix("range: bytes=")));
        }
        all
    }

    #[tokio::test]
    async fn a_file_arrives_and_is_checked() {
        let folder = Folder::new("good");
        let (requests, steps, path) = Server::new(data()).run(&folder).await;
        assert_eq!(fs::read(path.unwrap()).unwrap(), data());
        assert_eq!(requests.len(), 1);
        let total = data().len() as u64;
        assert_eq!(steps[0], UpdateStep::Download { done: 0, total });
        let all = UpdateStep::Download { done: total, total };
        assert_eq!(steps[steps.len() - 2..], [all, UpdateStep::Checking]);
        // Nothing about the device.
        let mut lines: Vec<&str> = requests[0].lines().skip(1).collect();
        lines.retain(|l| !l.is_empty() && !l.starts_with("host: "));
        lines.sort_unstable();
        assert_eq!(lines, ["accept: */*", "user-agent: Sharelink"]);

        // It is not downloaded again, for example after Android's question.
        let (requests, _, path) = Server::new(data()).run(&folder).await;
        assert!(path.is_ok());
        assert_eq!(requests.len(), 0);
    }

    #[tokio::test]
    async fn it_continues_after_each_break() {
        let folder = Folder::new("breaks");
        let mut server = Server::new(data());
        // More breaks than it has pauses: those with progress do not count.
        server.breaks = vec![100_000; 6];
        let (requests, steps, path) = server.run(&folder).await;
        assert_eq!(fs::read(path.unwrap()).unwrap(), data());
        let from = ranges(&requests);
        assert_eq!(from.len(), 7);
        assert_eq!(from[..2], [None, Some("100000-")]);
        assert_eq!(from[6], Some("600000-"));
        let waits = steps.iter().filter(|s| **s == UpdateStep::Waiting);
        assert_eq!(waits.count(), 6);
    }

    #[tokio::test]
    async fn it_gives_up_and_continues_the_next_time() {
        let folder = Folder::new("later");
        let mut server = Server::new(data());
        server.breaks = vec![100_000, 0, 0, 0, 0];
        let (requests, _, path) = server.run(&folder).await;
        assert!(path.unwrap_err().contains("connection was lost"));
        assert_eq!(requests.len(), 4, "the first, and one after each pause");
        assert_eq!(folder.files(), [100_000]);

        let (requests, _, path) = Server::new(data()).run(&folder).await;
        assert_eq!(fs::read(path.unwrap()).unwrap(), data());
        assert_eq!(ranges(&requests), [Some("100000-")]);
    }

    #[tokio::test]
    async fn a_server_that_cannot_continue_starts_again() {
        let folder = Folder::new("ranges");
        let mut server = Server::new(data());
        server.breaks = vec![100_000];
        server.ranges = false;
        let (requests, _, path) = server.run(&folder).await;
        assert_eq!(fs::read(path.unwrap()).unwrap(), data());
        assert_eq!(requests.len(), 2);
    }

    #[tokio::test]
    async fn a_file_that_changed_meanwhile_is_not_mixed() {
        let folder = Folder::new("changed");
        let mut server = Server::new(data());
        server.breaks = vec![100_000, 0, 0, 0, 0];
        assert!(server.run(&folder).await.2.is_err());

        // With its list, as a new file.
        let other: Vec<u8> = data().iter().map(|b| b ^ 1).collect();
        let mut server = Server::new(other.clone());
        server.breaks = vec![50_000, 0, 0, 0, 0];
        let (requests, _, path) = server.run(&folder).await;
        assert!(path.is_err());
        assert_eq!(ranges(&requests)[0], None);
        assert_eq!(folder.files(), [50_000], "the other part is gone");

        // Without its list, so that the start and the end do not fit.
        let mut server = Server::new(other);
        server.data = data();
        let (_, _, path) = server.run(&folder).await;
        assert!(path.unwrap_err().contains("checksum"));
        assert_eq!(folder.files(), [0; 0]);

        // Shorter than what is there already.
        let mut server = Server::new(data());
        server.breaks = vec![100_000, 0, 0, 0, 0];
        assert!(server.run(&folder).await.2.is_err());
        let mut server = Server::new(data());
        server.data.truncate(10);
        let (requests, _, path) = server.run(&folder).await;
        assert!(path.unwrap_err().contains("checksum"));
        assert_eq!(ranges(&requests), [Some("100000-"), None]);
        assert_eq!(folder.files(), [0; 0]);
    }

    #[tokio::test]
    async fn a_damaged_file_is_deleted() {
        let folder = Folder::new("damaged");
        let mut server = Server::new(data());
        server.data[123_456] ^= 1;
        let (requests, _, path) = server.run(&folder).await;
        assert!(path.unwrap_err().contains("checksum"));
        assert_eq!(folder.files(), [0; 0]);
        assert_eq!(requests.len(), 1, "it is not tried again by itself");
    }

    #[tokio::test]
    async fn without_a_clear_checksum_nothing_is_downloaded() {
        let good = sum(&data());
        for list in [
            String::new(),
            format!("{good}  other-file\n"),
            format!("{good}  {FILE}x\n"),
            format!("{good} {FILE}\n"),
            format!("{}  {FILE}\n", &good[1..]),
            format!("{}g  {FILE}\n", &good[1..]),
            format!("{good}  {FILE}\n{good}  {FILE}\n"),
            format!("{good}  {FILE}\n{}  {FILE}\n", sum(b"x")),
            "<html>Sign in to this Wi-Fi</html>".into(),
        ] {
            let folder = Folder::new("list");
            let mut server = Server::new(data());
            server.list = list.clone().into();
            let (requests, _, path) = server.run(&folder).await;
            assert!(path.unwrap_err().contains("no checksum"), "{list}");
            assert_eq!(requests.len(), 0, "{list}");
        }
        let folder = Folder::new("long-list");
        let mut server = Server::new(data());
        server.list = vec![b'\n'; LARGEST_LIST + 1];
        assert!(
            server
                .run(&folder)
                .await
                .2
                .unwrap_err()
                .contains("too long")
        );
    }

    #[tokio::test]
    async fn too_little_space_is_said_before_the_download() {
        let folder = Folder::new("space");
        // The file, and twice its size besides, as the tests ask for.
        let server = Server::new(data());
        let (_, steps, path) = server.run_with(&folder, |_| Some(3_599_999)).await;
        let error = path.unwrap_err();
        assert!(error.contains("free space"), "{error}");
        assert!(error.contains("4 MB"), "{error}");
        assert_eq!(steps, []);
        assert_eq!(folder.files(), [0; 0]);
        let server = Server::new(data());
        let enough = server.run_with(&folder, |_| Some(3_600_000)).await.2;
        assert!(enough.is_ok());
    }

    #[tokio::test]
    async fn an_endless_or_huge_file_is_refused() {
        let folder = Folder::new("endless");
        let mut server = Server::new(data());
        server.endless = true;
        assert!(server.run(&folder).await.2.is_err());
        assert_eq!(folder.files(), [0; 0]);
        for range in ["bytes 5-99/100", "bytes 5-99/*", "bytes 6-99/100", ""] {
            let good = range == "bytes 5-99/100";
            assert_eq!(total_of(range, 5).is_some(), good, "{range}");
        }
        for odd in [
            "bytes 5-98/100",
            "bytes 5-18446744073709551615/18446744073709551615",
            "bytes 5-4/5",
        ] {
            assert_eq!(total_of(odd, 5), None, "{odd}");
        }
    }

    #[tokio::test]
    async fn no_other_host_is_contacted() {
        let other = TcpListener::bind("127.0.0.1:0").unwrap();
        other.set_nonblocking(true).unwrap();
        let to = other.local_addr().unwrap();
        let folder = Folder::new("host");
        let mut server = Server::new(data());
        server.elsewhere = Some(format!("http://{to}/storage/"));
        let (_, _, path) = server.run(&folder).await;
        assert!(path.unwrap_err().contains("unknown address"));
        assert!(other.accept().is_err(), "it followed");
        // The real one, against names that only look like it.
        let storage = Source::github().storage;
        for bad in [
            "https://release-assets.githubusercontent.com.example.com/x",
            "https://release-assets.githubusercontent.com@example.com/x",
            "https://release-assets.githubusercontent.com:81/x",
            "http://release-assets.githubusercontent.com/x",
            "https://example.com/https://release-assets.githubusercontent.com/",
            "//release-assets.githubusercontent.com/x",
        ] {
            assert!(!bad.starts_with(&storage), "{bad}");
        }
    }

    #[tokio::test]
    async fn errors_end_it_or_are_tried_again() {
        let folder = Folder::new("errors");
        let mut server = Server::new(data());
        // The second is what an address in the storage gives once it expired.
        server.errors = vec!["500 Oops", "403 Forbidden", "503 Busy"];
        assert!(server.run(&folder).await.2.is_ok());

        let folder = Folder::new("missing");
        let mut server = Server::new(data());
        server.errors = vec!["404 Not Found"];
        let (requests, _, path) = server.run(&folder).await;
        assert!(path.unwrap_err().contains("404"));
        assert_eq!(requests.len(), 1);
    }

    #[test]
    fn a_release_asks_only_github() {
        let source = Source::github();
        if TEST_SERVER.is_none() {
            assert!(source.https_only);
            assert!(source.releases.starts_with("https://github.com/"));
        }
    }

    /// Downloads a real file. By hand only, since tests must not depend on it:
    /// `cargo test -p sharelink-core --lib -- --ignored github`
    #[tokio::test]
    #[ignore = "asks github.com"]
    async fn github_has_the_files() {
        let folder = Folder::new("github");
        let version = Version::parse("0.1.6").unwrap();
        let source = Source::github();
        let file = "sharelink-linux.tar.gz";
        let done = download(&source, &folder.0, version, file, 2, &|_| {}).await;
        assert!(done.is_ok(), "{done:?}");
    }
}
