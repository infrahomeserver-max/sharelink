//! Connects the Flutter app to `sharelink-core`. The only logic is in
//! `sealer.rs`, for what Android does to the app while it starts.
//! `frb_generated.rs` is generated. Run scripts/app-check.sh to update it.

pub mod api;
#[allow(clippy::all, unused_qualifications)]
mod frb_generated;
mod sealer;
