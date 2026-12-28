//! Command-line tool for sending files between paired devices on one network.

use clap::{Parser, Subcommand};
use sharelink_core::{
    ConnectionNews, KeyError, Store, connect_to_pair, device_name, remove_old_transfers,
    send_until_done,
};
use sharelink_net::{
    About, Attempt, Continues, EndpointId, Inbound, IncomingOffer, Invite, Names, Node, OnProgress,
    PairRequest, PairedDevice, SecretKey, SourceFile, answer_asked, answer_pairing, pair_by_code,
    pair_by_link, receive, refuse_unpaired, tell_removed, temporary_name, wait_for_sender,
};
use std::error::Error;
use std::io::Write;
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::task::JoinSet;

type Result<T> = std::result::Result<T, Box<dyn Error + Send + Sync>>;

/// Only one question is asked at a time.
static PROMPT: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

#[derive(Parser)]
#[command(
    name = "sharelink",
    version = sharelink_net::VERSION_TEXT,
    about = "Send files between your devices on the same network, encrypted"
)]
struct Args {
    /// Folder holding this device's key and its list of paired devices
    #[arg(long, global = true)]
    identity: Option<PathBuf>,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Show this device's ID
    Id,
    /// Pair with a device. Without options, shows a link for the other device
    Pair {
        /// Link shown by the other device
        link: Option<Invite>,
        /// Pair by comparing a code, with a device that is running `pair`
        #[arg(long, conflicts_with = "link")]
        with: Option<EndpointId>,
        /// Name the other device will save. Strangers see a temporary one
        #[arg(long)]
        name: Option<String>,
        /// Address of the other device, if it is not found automatically
        #[arg(long)]
        addr: Option<SocketAddr>,
    },
    /// List paired devices
    Devices,
    /// Remove a paired device, by name or ID
    Unpair { device: String },
    /// Create a new key, if the old one cannot be used. Removes all paired devices
    StartOver,
    /// Wait for files from paired devices
    Receive {
        /// Folder to save files in
        folder: PathBuf,
        /// Accept everything from paired devices without asking
        #[arg(long)]
        yes: bool,
        /// Stop after one complete transfer
        #[arg(long)]
        once: bool,
    },
    /// Send files or folders. Run the same command again to resume
    Send {
        #[arg(required = true)]
        paths: Vec<PathBuf>,
        /// Name or ID of the receiving device
        #[arg(long)]
        to: String,
        /// Address of the device, if it is not found automatically
        #[arg(long)]
        addr: Option<SocketAddr>,
    },
}

#[tokio::main]
async fn main() {
    let code = match run(Args::parse()).await {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("Error: {e}");
            1
        }
    };
    // Returning would wait for a question that is still open.
    std::process::exit(code);
}

async fn run(args: Args) -> Result<()> {
    let folder = match args.identity {
        Some(folder) => folder,
        None => Store::default_folder().ok_or("no home folder found. Use --identity")?,
    };
    let store = Store::open(&folder)?;
    match &args.command {
        Command::Id => {
            println!("{}", load_key(&store)?.public());
            return Ok(());
        }
        Command::StartOver => {
            let question = "This device gets a new identity, and every device must be paired \
                            again. Remove it on those devices too. Continue?";
            if !ask(question.into()).await {
                return Err("nothing was changed".into());
            }
            store.start_over()?;
            println!("New ID: {}", load_key(&store)?.public());
            return Ok(());
        }
        Command::Devices => {
            let about = store.about();
            for device in store.devices()? {
                let removed = about.get(&device.id).is_some_and(|info| info.removed_us);
                let note = if removed { "  (removed you)" } else { "" };
                println!("{}  {}{note}", device.id, device.name);
            }
            return Ok(());
        }
        Command::Unpair { device } => {
            let paired = store.devices()?;
            let device = store.find(device)?;
            store.remove(device.id)?;
            println!("Removed {}.", device.name);
            let tell = tell_device(&store, &paired, device.id);
            match tokio::time::timeout(Duration::from_secs(10), tell).await {
                Ok(Ok(())) => println!("It has been told."),
                _ => println!("It could not be told now. It finds out when it next connects."),
            }
            return Ok(());
        }
        _ => {}
    }

    let node = Node::start(load_key(&store)?, true).await?;
    node.set_paired(&store.devices()?);
    let work = async {
        match args.command {
            Command::Pair {
                link,
                with,
                name,
                addr,
            } => {
                let name = name.unwrap_or_else(device_name);
                let device = match (link, with) {
                    (Some(link), _) => join_by_link(&node, &name, link, addr).await?,
                    (None, Some(id)) => join_by_code(&node, &name, id, addr).await?,
                    (None, None) => show_link(&node, &name).await?,
                };
                println!("Paired with {}.", device.name);
                Ok(store.add(device)?)
            }
            Command::Receive { folder, yes, once } => {
                receive_all(&node, &store, &folder, yes, once).await
            }
            Command::Send { paths, to, addr } => {
                send_paths(&node, &store, store.find(&to)?, &paths, addr).await
            }
            Command::Id | Command::Devices | Command::Unpair { .. } | Command::StartOver => Ok(()),
        }
    };
    tokio::pin!(work);
    let result = tokio::select! {
        result = &mut work => result,
        _ = tokio::signal::ctrl_c() => {
            eprintln!("\nStopping. An unfinished transfer resumes when sent again.");
            // Ends transfers with an error, which makes them save their state.
            node.close().await;
            let _ = tokio::time::timeout(Duration::from_secs(5), work).await;
            return Err("stopped".into());
        }
    };
    node.close().await;
    result
}

fn load_key(store: &Store) -> Result<SecretKey> {
    store.key().map_err(|e| match e {
        KeyError::Unreadable(_) => {
            format!("{e}.\nTo use a new key and pair again, run `sharelink start-over`").into()
        }
        KeyError::Io(_) => e.into(),
    })
}

async fn join_by_link(
    node: &Node,
    name: &str,
    mut link: Invite,
    addr: Option<SocketAddr>,
) -> Result<PairedDevice> {
    link.addrs.extend(addr);
    let conn = connect_to_pair(node, link.id, &link.addrs).await?;
    eprintln!("Confirm on the other device.");
    Ok(pair_by_link(&conn, node.id(), name, &link).await?)
}

async fn join_by_code(
    node: &Node,
    name: &str,
    id: EndpointId,
    addr: Option<SocketAddr>,
) -> Result<PairedDevice> {
    let addrs: Vec<SocketAddr> = addr.into_iter().collect();
    let conn = connect_to_pair(node, id, &addrs).await?;
    let shown = temporary_name()?;
    println!("This device appears as \"{shown}\".");
    let names = Names {
        shown: &shown,
        real: name,
    };
    Ok(pair_by_code(&conn, node.id(), names, confirm_pairing).await?)
}

async fn show_link(node: &Node, name: &str) -> Result<PairedDevice> {
    let invite = Invite::new(node.id(), node.addresses())?;
    let open = invite.open();
    node.allow_pairing(true);
    // Lets `pair --with` find this device by its ID.
    let shown = temporary_name()?;
    let names = Names {
        shown: &shown,
        real: name,
    };
    node.announce(Some(&shown));
    print_sockets(node);
    println!("On the other device, run `sharelink pair` with this link within 5 minutes.");
    println!("Anyone who has it can ask to pair, so share it privately:\n\n{invite}\n");
    println!("Or run: sharelink pair --with {}", node.id());
    println!("This device then appears as \"{shown}\".");
    while let Some(attempt) = node.accept().await {
        match attempt.finish().await {
            Ok(Inbound::Pairing(conn)) => {
                let me = node.id();
                match answer_pairing(&conn, me, names, Some(&open), confirm_pairing).await {
                    Ok(device) => return Ok(device),
                    Err(e) => eprintln!("Pairing failed: {e}"),
                }
            }
            Ok(Inbound::Transfer(conn)) => refuse_unpaired(&conn),
            Err(e) => eprintln!("{e}"),
        }
    }
    Err("stopped".into())
}

async fn confirm_pairing(request: PairRequest) -> bool {
    let name = request.device.name;
    match request.code {
        Some(code) => {
            println!("\nCode: {code}\n");
            ask(format!("Does \"{name}\" show exactly the same code?")).await
        }
        None => ask(format!("Pair with \"{name}\"?")).await,
    }
}

/// Tells a device that it was removed. `paired` still has it, so that it can be
/// found.
async fn tell_device(store: &Store, paired: &[PairedDevice], id: EndpointId) -> Result<()> {
    let node = Node::start(load_key(store)?, true).await?;
    node.set_paired(paired);
    let conn = node.connect(id, &[]).await?;
    tell_removed(&conn).await?;
    node.close().await;
    Ok(())
}

/// Notes that a device has removed this one, if that is why it failed.
fn note_removed(store: &Store, id: EndpointId, error: &sharelink_net::Error) {
    if matches!(error, sharelink_net::Error::Removed)
        && let Err(e) = store.mark_removed(id, true)
    {
        eprintln!("This could not be saved: {e}");
    }
}

/// Keeps the current name of a paired device. The transfer does not need it.
fn remember(store: &Store, id: EndpointId, about: &About) {
    if let Err(e) = store.met(id, about) {
        eprintln!("The name of the other device could not be saved: {e}");
    }
}

async fn send_paths(
    node: &Node,
    store: &Store,
    to: PairedDevice,
    paths: &[PathBuf],
    addr: Option<SocketAddr>,
) -> Result<()> {
    let mut files = Vec::new();
    for path in paths {
        let (found, skipped) =
            SourceFile::collect(path).map_err(|e| format!("{}: {e}", path.display()))?;
        files.extend(found);
        for path in skipped {
            eprintln!("Skipped {}: not a plain file", path.display());
        }
    }
    if files.is_empty() {
        return Err("there are no files to send".into());
    }
    eprintln!("Connecting to {}...", to.name);
    let addrs: Vec<SocketAddr> = addr.into_iter().collect();
    let start = Instant::now();
    let news = |news: ConnectionNews| match news {
        ConnectionNews::Lost(e) => eprintln!("\n{e}. Trying again..."),
        ConnectionNews::Met(about) => remember(store, to.id, &about),
        ConnectionNews::Runs(_) => {}
    };
    let never = tokio::sync::Notify::new();
    let addrs = || std::future::ready(addrs.clone());
    let sent = send_until_done(node, to.id, addrs, &files, progress(), news, &never).await;
    if let Err(sharelink_net::Error::Paused) = sent {
        return Err("paused on the other device. Run the same command to continue".into());
    }
    let network = sent.inspect_err(|e| note_removed(store, to.id, e))?;
    let time = start.elapsed().as_secs_f64();
    let bytes: u64 = files.iter().map(SourceFile::size).sum();
    let speed = bytes as f64 / 1e6 / time;
    eprintln!("\nSent in {time:.1} s, {speed:.0} MB/s ({network}).");
    Ok(())
}

async fn receive_all(
    node: &Node,
    store: &Store,
    folder: &Path,
    yes: bool,
    once: bool,
) -> Result<()> {
    if !folder.is_dir() {
        return Err(format!("{} is not a folder", folder.display()).into());
    }
    let removed = remove_old_transfers(folder);
    if removed.files > 0 || removed.bytes > 0 {
        eprintln!(
            "Deleted {} partly received files ({:.1} MB) that got nothing new in 7 days.",
            removed.files,
            removed.bytes as f64 / 1e6
        );
    }
    print_sockets(node);
    let mut transfers = JoinSet::new();
    loop {
        tokio::select! {
            attempt = node.accept() => {
                let Some(attempt) = attempt else { break };
                let (node, store) = (node.clone(), store.clone());
                let folder = folder.to_path_buf();
                // Separate tasks, so one device cannot hold up the others.
                transfers.spawn(async move {
                    receive_one(attempt, &node, &store, &folder, yes).await
                });
            }
            Some(done) = transfers.join_next() => match done? {
                Ok(()) if once => return Ok(()),
                Ok(()) => {}
                Err(e) => eprintln!("\nTransfer failed: {e}"),
            },
        }
    }
    // Closed while transfers were running. Let them save their state.
    while transfers.join_next().await.is_some() {}
    Ok(())
}

async fn receive_one(
    attempt: Attempt,
    node: &Node,
    store: &Store,
    folder: &Path,
    yes: bool,
) -> Result<()> {
    let Inbound::Transfer(conn) = attempt.finish().await? else {
        return Err("unexpected pairing request".into());
    };
    let id = conn.remote_id();
    let Some(device) = store.devices()?.into_iter().find(|d| d.id == id) else {
        refuse_unpaired(&conn);
        return Err(format!("refused {id}, which is not paired").into());
    };
    let decide = async |offer: IncomingOffer| {
        remember(store, id, &offer.about);
        let name = offer.about.name.clone();
        yes || accept_offer(name.as_ref().unwrap_or(&device.name), offer).await
    };
    let received = receive(&conn, node, folder, decide, progress()).await;
    if let Err(sharelink_net::Error::Paused) = received {
        return Err(format!("{} paused it. It continues when sent again", device.name).into());
    }
    if let Err(sharelink_net::Error::Removed) = received {
        note_removed(store, id, &sharelink_net::Error::Removed);
        return Err(format!("{} removed this device", device.name).into());
    }
    if let Err(sharelink_net::Error::Asked(_)) = received {
        // This tool remembers nothing that it was sending.
        answer_asked(&conn, Continues::Gone);
        return Err(format!("{} asked for a transfer that has ended", device.name).into());
    }
    for path in received? {
        println!("\nSaved {}", path.display());
    }
    wait_for_sender(&conn).await;
    Ok(())
}

async fn accept_offer(from: &str, offer: IncomingOffer) -> bool {
    let mut text = format!("\n{from} wants to send {} bytes:\n", offer.total_size);
    for (name, size) in offer.files.iter().take(20) {
        // Escaped, since a name could contain terminal control codes.
        text += &format!("  {} ({size} bytes)\n", name.escape_debug());
    }
    if offer.files.len() > 20 {
        text += &format!("  and {} more\n", offer.files.len() - 20);
    }
    ask(text + "Accept?").await
}

async fn ask(question: String) -> bool {
    let _turn = PROMPT.lock().await;
    print!("{question} [y/N] ");
    let _ = std::io::stdout().flush();
    let answer = tokio::task::spawn_blocking(|| {
        let mut line = String::new();
        std::io::stdin().read_line(&mut line).map(|_| line)
    });
    matches!(answer.await, Ok(Ok(line)) if line.trim().eq_ignore_ascii_case("y"))
}

fn print_sockets(node: &Node) {
    for socket in node.sockets() {
        println!("Listening on {socket}");
    }
}

fn progress() -> OnProgress {
    let last = Mutex::new(Instant::now());
    Arc::new(move |p| {
        let Ok(mut last) = last.lock() else { return };
        if p.file_done == p.file_size || last.elapsed() > Duration::from_millis(200) {
            *last = Instant::now();
            let percent = p.file_done as f64 * 100.0 / p.file_size.max(1) as f64;
            eprint!("\rFile {}: {percent:.0}%   ", p.file_index + 1);
        }
    })
}
