//! What the desktop app's program does instead of opening a window, when an
//! update starts it with a special argument. See `docs/SPEC.md`, section 9.6.

/// The runners in `app/linux`, `app/windows` and `app/macos` call this first if
/// an argument begins with `--sharelink-`. Returns the code to end with, or -1
/// if the app should start as usual.
// SAFETY: no other library in the app has this name. It takes and returns plain
// values only.
#[unsafe(no_mangle)]
pub extern "C" fn sharelink_update_tool() -> i32 {
    sharelink_core::update_tool(std::env::args_os()).unwrap_or(-1)
}
