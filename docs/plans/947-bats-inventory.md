## Prediction
- Hypothesis: reconciling stale Bats records will reduce the path difference to zero.
- Measurement: compare tracked Bats paths with inventory paths, then check the hosted Rust inventory test.
- Success: zero missing or extra paths and one passing inventory test. Track recurrence over seven days after merge.
- Pivot: if any difference remains or the test fails again within seven days, inspect discovery and synchronization.
- Anchor: [issue 947](https://github.com/fyodoriv/dotfiles/issues/947).

At base commit `2c4c17bd`, the ledger and tree both contain 381 Bats paths.
The blob IDs differ for `tests/heavy-run.bats` and `tests/realtime-hold.bats`.
