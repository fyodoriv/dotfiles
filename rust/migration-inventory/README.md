# Rust migration inventory (frozen)

New Rust port work is frozen ([#987](https://github.com/fyodoriv/dotfiles/issues/987)).
Existing Rust binaries (`rust/app-priority`, `rust/hook-status`, and
`migration-check`) and their tests keep working. Bug fixes to existing Rust
code are allowed and are recorded in the issue and PR body. The historical
migration plan is archived in
[#1082](https://github.com/fyodoriv/dotfiles/issues/1082#issuecomment-7703296688).

Plans and predictions live in GitHub issues and PR bodies, never in
`docs/plans/`. Non-markdown inventory inputs and receipts that used to live
in `docs/plans/` now live in [`reviews/`](reviews/).

## What is here

- `inventory.tsv` and `observations.tsv`: every tracked path's owner,
  caller, state, and review anchor, plus static embedded-program findings.
- `reviews/`: pinned source receipts, boundary reviews, the heavy-run route
  inventory, and their Python checkers.
- `src/` and `tests/`: the offline `migration-check` binary and ledger tests.

`migration-check inventory --check` still exits 2 by design: static shell
scanning cannot prove complete embedded and generated discovery.

## Regenerating the ledgers

After committing source changes, from the repository root:

```bash
heavy-run cargo build --locked --offline --release --manifest-path rust/migration-inventory/Cargo.toml
heavy-run --exclusive bash scripts/inventory-ledger-refresh.sh
```

The refresh commits only the two TSV ledgers and
`reviews/rust-embedded-discovery-review.json`, repeating until `--check`
passes because the review JSON is itself pinned by blob id.

## Documentation ledger

Regular non-shebang Markdown under `docs/` is `out-of-scope` with caller
`documentation` and reviewer `documentation-scope-review`, anchored at this
file (`rust/migration-inventory/README.md`).
