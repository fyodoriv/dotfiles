# Feature value audit plan

Status: prediction recorded before documentation edits.

- **Hypothesis** — A single ranked guide will help readers choose which dotfiles
  features to use. Four common entry points will link to the guide. Each ranked
  feature will state its benefit, attention cost, activation and source.
- **Measurement** — Cross-check the guide against tracked command routes, doctor
  modules, LaunchAgent declarations and settings using `git ls-files` and `rg`.
  Check changed links, recalculate each rank, and run `git diff --check` and
  `make lint`. Verify the docs contract and other required gates in PR CI.
- **Success** — Four entry points link to the guide, zero ranked rows lack a
  benefit, cost, activation or source, zero uncovered commands, modules or
  LaunchAgents in the inventory cross-check, and zero broken new links.
- **Pivot** — If even one surface is missing, correct the inventory or add its
  source and explain its scope before publishing. If a feature's claimed effect
  cannot be traced, describe the implemented mechanism and limit the claim.
- **Anchor** — [Use cases](../user-stories/README.md),
  [action registry](../../bin/dotfiles-actions), and
  [docs contract](../../tests/docs-contract.bats).

Milestones: audit source, write the guide and entry points, validate coverage
and links, deliver through PR CI, and explain the ranking.
