//! Lets a build made for a test get its updates from a test server.
//!
//! The file `test-server` in the project folder has its address. Git ignores the
//! file, only `scripts/ci-update-build.sh` writes it, and `build-version.sh check`
//! refuses any build that has the mark at the end of that address. A normal build
//! has no such address, and no setting that could give it one.

use std::fs;
use std::path::Path;

fn main() {
    let file = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../test-server");
    println!("cargo::rerun-if-changed=build.rs");
    // A path that does not exist would make every build start here again.
    let Ok(address) = fs::read_to_string(&file) else {
        return;
    };
    println!("cargo::rerun-if-changed={}", file.display());
    let address = address.trim();
    assert!(
        address.starts_with("http://127.0.0.1:") && address.ends_with("/sharelink-test-server"),
        "the test server must be on this computer, and have the mark in its address"
    );
    println!("cargo::rustc-env=SHARELINK_TEST_SERVER={address}");
}
