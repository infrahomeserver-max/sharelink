//! Stands in for sharelink-core in scripts/windows-check.sh, which has no C
//! compiler for Windows. It has the real install.rs, and only what that needs.
#[path = "../../crates/sharelink-core/src/install.rs"]
mod install;
pub use install::{Limits, Place, install_for_test, run_tool, update_tool};

mod update {
    #[derive(Clone, Copy)]
    pub(crate) struct Version(u32);

    impl Version {
        pub(crate) fn parse(text: &str) -> Option<Self> {
            text.parse().ok().map(Self)
        }
    }

    impl std::fmt::Display for Version {
        fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
            self.0.fmt(f)
        }
    }
}

/// What the real crate uses besides.
pub fn used(place: &Place) -> bool {
    Place::here().is_some() && place.parent().exists()
}
