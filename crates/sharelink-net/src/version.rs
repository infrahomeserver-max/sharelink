//! Which build this is. `build.rs` sets it.

/// For example `0.1.0-rc.1`, or `0.1.0-dev` for a build without a version tag.
pub const VERSION: &str = env!("SHARELINK_VERSION");

/// The same with the commit, for example `0.1.0-rc.1 (build 1234567)`.
pub const VERSION_TEXT: &str = concat!(
    env!("SHARELINK_VERSION"),
    " (build ",
    env!("SHARELINK_COMMIT"),
    ")"
);

/// Keeps the text in one piece in the program, where CI looks for it.
#[used]
static KEPT: &str = VERSION_TEXT;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_version_is_complete() {
        let commit = env!("SHARELINK_COMMIT");
        assert!(VERSION.starts_with(env!("CARGO_PKG_VERSION")), "{VERSION}");
        assert!(commit == "unknown" || commit.len() >= 7, "{commit}");
        assert_eq!(VERSION_TEXT, format!("{VERSION} (build {commit})"));

        // On GitHub, it must be exactly the commit and tag that is being built.
        let var = |name| std::env::var(name).unwrap_or_default();
        if var("GITHUB_ACTIONS") == "true" {
            assert!(var("GITHUB_SHA").starts_with(commit), "{commit}");
            if var("GITHUB_REF_TYPE") == "tag" {
                assert_eq!(var("GITHUB_REF_NAME"), format!("v{VERSION}"));
            } else {
                assert!(VERSION.ends_with("-dev"), "{VERSION}");
            }
        }
    }
}
