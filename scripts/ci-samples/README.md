# Samples of CI runs

For `scripts/ci-flow-test.sh`. Cut down from what GitHub answered about runs of this repository. Each folder looks like what `scripts/ci-status.sh` saves in `target/logs/ci/<run>/`.

| Folder | From |
|---|---|
| `green`, `green-tag` | Real: runs 27 and 31, the latter for the tag v0.1.2 |
| `no-machine` | Real: run 33. The annotation is not in it, since it was not saved then |
| `real-failure` | Real: the emulator job of run 52056637712, with a shortened log |
| `cancelled` | Real: run 23, cancelled by hand. The test adds an invented newer run to make it "superseded" |
| `refused` | Real jobs of run 34, but **an invented log**, since no log with a refused download was saved |
