//! Chunking, hashing, safe file names, and the on-disk state behind resume.
//! See `docs/SPEC.md`, section 7.

pub mod chunk;
pub mod cleanup;
mod finished;
mod journal;
pub mod name;
pub mod partial;

pub use chunk::{Hash, Layout};
pub use finished::Finished;
pub use partial::{CheckedFile, FileMeta, PartialFile, check_space, free_space};

#[derive(Debug)]
pub enum Error {
    Io(std::io::Error),
    /// The peer sent something invalid.
    Invalid(&'static str),
    /// Data does not match its hash.
    HashMismatch,
    /// Another transfer is already writing this file.
    Busy,
}

pub type Result<T> = std::result::Result<T, Error>;

impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(e) => e.fmt(f),
            Self::Invalid(what) => write!(f, "invalid data from peer: {what}"),
            Self::HashMismatch => write!(f, "data does not match its hash"),
            Self::Busy => write!(f, "this file is already being received"),
        }
    }
}

impl std::error::Error for Error {}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        Self::Io(e)
    }
}
