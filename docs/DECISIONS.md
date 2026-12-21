# Decisions

Small decisions made without asking, one line each.

- 2026-12-21: CI builds the Android app with the Java 21 that GitHub's machine already has, because Android's lint crashes on Java 17. Lint stays on.
- 2026-12-21: A tag such as `v0.1.0-test1` publishes a pre-release with the `gh` that GitHub's machine already has, so no new action is needed. Other tags are refused until builds are signed.
