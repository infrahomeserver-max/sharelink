//! Puts the version of this build into the program.
//!
//! CI writes it to the file `build-version`, see `scripts/build-version.sh`.
//! Without that file, this is a developer's own build of the current commit.

use std::fs;
use std::path::Path;
use std::process::Command;

fn main() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("../..");
    println!("cargo::rerun-if-changed=build.rs");
    // Notices the file when it is new, too.
    println!("cargo::rerun-if-env-changed=GITHUB_REF_NAME");
    // A path that does not exist would make every build start here again.
    for watched in ["build-version", ".git/HEAD", ".git/logs/HEAD"] {
        let path = root.join(watched);
        if path.exists() {
            println!("cargo::rerun-if-changed={}", path.display());
        }
    }

    let core = env!("CARGO_PKG_VERSION");
    let (version, commit) = match fs::read_to_string(root.join("build-version")) {
        Ok(text) => {
            let parts = text.trim().split_once('\t');
            let (version, commit) = parts.expect("build-version needs a version and a commit");
            (version.to_owned(), commit.to_owned())
        }
        Err(_) => (format!("{core}-dev"), commit_here(&root)),
    };
    let rest = version.strip_prefix(core);
    let number = |rc: &str| !rc.is_empty() && rc.bytes().all(|b| b.is_ascii_digit());
    let fits = rest.is_some_and(|rest| {
        rest.is_empty() || rest == "-dev" || rest.strip_prefix("-rc.").is_some_and(number)
    });
    assert!(fits, "build-version has {version}, but Cargo.toml {core}");
    assert!(!commit.is_empty(), "build-version has no commit");

    println!("cargo::rustc-env=SHARELINK_VERSION={version}");
    println!("cargo::rustc-env=SHARELINK_COMMIT={commit}");
}

/// Source code without git has no commit.
fn commit_here(root: &Path) -> String {
    let git = Command::new("git")
        .args(["rev-parse", "--short=7", "HEAD"])
        .current_dir(root)
        .output();
    git.ok()
        .filter(|out| out.status.success())
        .and_then(|out| String::from_utf8(out.stdout).ok())
        .map(|commit| commit.trim().to_owned())
        .filter(|commit| !commit.is_empty())
        .unwrap_or_else(|| "unknown".into())
}
