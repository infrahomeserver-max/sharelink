# Sharelink: project rules

Cross-platform app (Linux, Windows, macOS, Android) that sends files between paired devices, end-to-end encrypted, over the best available path. Rust core, Flutter UI.

- Design: `docs/SPEC.md`. Read the relevant section before changing behaviour.
- Phases and acceptance tests: `docs/PLAN.md`.
- **Current scope, approved 2026-12-20:** same-Wi-Fi transfer, pairing and resume (Phases 0 to 3), then the Flutter app (Phase 5) and the phone hotspot (Phase 6, step 2). The internet relay (Phase 4) is not approved: do not build it.

## Hard rules

- Commit and push only when the owner asks. Work on `main`, and never force-push.
- If the sandbox blocks a push, give the owner the command to run. Do not work around it.
- Stay inside this project folder. Do not read, or request access to, anything outside it.
- Do not add a dependency or network host without first telling the owner which and why. This includes build tools, CI actions and transitive services. Give the license too.
- Never put keys, tokens or secrets in the repo, including in tests, logs and examples. Tests generate their own keys.
- Use the file edit and write tools for changes. Keep shell commands short and simple: no long heredocs, no complex quoting.
- Work only within the approved scope above, in phase order. Anything else needs approval.
- Toolchains live in `.toolchain/`, which git ignores. Install nothing outside the project folder.

## Git

- Stage files by name. Do not use `git add -A` or `git add .`: the sandbox shows placeholder files such as `.bashrc` and `.mcp.json` that must not be committed.

## Design rules

- Only `sharelink-net` may use iroh types.
- Use `presets::Minimal` with our own relays. Never contact n0's public relays or DNS by default.
- Do not use 0-RTT, iroh's unstable features or our own cryptographic primitives.
- Treat everything from a peer as hostile, even when paired: paths, sizes, counts and names.
- No protocol or security logic in Dart.
- A change to a message, file format or the pairing flow updates `docs/SPEC.md` in the same commit.
- If the spec is wrong or unclear, say so and propose a change. Do not silently diverge.

## Build limits

- This sandbox is Linux. Windows and macOS builds and tests run in GitHub Actions, after the owner pushes. Never claim those platforms work without a CI result.
- macOS signing and notarization need an Apple account, and Windows signing needs a certificate. Both stay in GitHub Actions secrets.
- Bluetooth, Wi-Fi Direct, permission prompts and real network speed need tests on real devices by the owner.
- Sandboxed commands have separate networks. Start both sides of a network test in one command.
- Never allow `169.254.169.254` in the sandbox. It is a cloud metadata address that Flutter probes. `scripts/env.sh` turns that off.

## Reporting

- State what was tested, where, and what was not. Show failing output.

## Commands

Run from the project folder, after `. scripts/env.sh`:

- Format and lint: `cargo fmt --all`, then `cargo clippy --workspace --all-targets -- -D warnings`
- Tests: `cargo test --workspace`
- App, from `app/`: `flutter analyze`, then `flutter test`. After changing `crates/sharelink-bridge/src/api`, first run `flutter_rust_bridge_codegen generate` there, then `cargo fmt --all`. Never edit the generated files.
- Two-process speed and crash test: `cargo build --release -p sharelink-cli`, then `bash scripts/e2e.sh`. Run nothing else meanwhile.
