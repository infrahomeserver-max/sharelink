//! Connects the Flutter app to `sharelink-core`. The only logic is in
//! `sealer.rs` and `running.rs`, for what Android does to the app's screen.
//! `frb_generated.rs` is generated. Run scripts/app-check.sh to update it.

pub mod api;
#[allow(clippy::all, unused_qualifications)]
mod frb_generated;
mod running;
mod sealer;
#[cfg(not(target_os = "android"))]
mod tool;
