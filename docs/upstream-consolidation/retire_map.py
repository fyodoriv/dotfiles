"""Retirement map for docs/upstream-consolidation.md.

Usage, from the repo root: python3 docs/upstream-consolidation/retire_map.py
"Removed" is measured at the anchor commit; "added" is an estimate of the glue.

Each entry: files removed, the upstream that takes the job, and the owned
lines that remain or get added (glue, SQL, config). Run from the repo root.
Prints removed, added, and net lines per feature for plan B (chezmoi stack)
and the extra rows plan A (Nix stack) adds on top of B.
"""
import glob
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402

def n(path):
    return common.count_lines(sorted(glob.glob(path)))

# (feature, upstream, [removed files/globs], added lines estimate, note)
PLAN_B = [
 ("doctor-repair", "osquery SQL pack (+ Fleet policies in the company layer)",
  ["modules/security/doctor.sh"], 350, "148 security checks become ~1 query each"),
 ("doctor-repair", "osquery preferences table, generated from data/macos-defaults.json",
  ["modules/macos/doctor.sh"], 40, "one generator, no hand-written check per key"),
 ("doctor-repair", "osquery launchd table",
  ["bin/dotfiles-launchagent-drift", "lib/launchagent-duplicates.sh"], 40, ""),
 ("doctor-repair", "chezmoi verify / chezmoi doctor; brew bundle check",
  ["modules/chezmoi/doctor.sh", "modules/tools/doctor.sh", "modules/local-bin/doctor.sh", "modules/extras/doctor.sh", "modules/editor/doctor.sh"], 20, ""),
 ("agent-performance", "pueue (group heavy, parallel N)",
  ["bin/heavy-run", "scripts/heavy-run-bench.sh"], 140, "keep a memory-pressure pause/start adapter and an orphan check"),
 ("chrome-browsers", "Finicky v4 config",
  ["bin/chromework-install", "bin/chromework-activate", "bin/chromework-open-url", "bin/chromework-fix-http-routing",
   ".chezmoiscripts/run_onchange_after_chromework-*.sh.tmpl"], 30, "one finicky.js rule per work host"),
 ("update-scheduler", "topgrade steps (mas, pnpm, npm, mise)",
  ["bin/dotfiles-mas-upgrade", "bin/dotfiles-npm-global-scripts", "bin/dotfiles-pnpm-global-update"], 15, "topgrade.toml keys"),
 ("update-scheduler", "mise (node pin and upgrade)",
  ["bin/dotfiles-node-upgrade", "lib/node-pin.sh"], 10, "mise.toml"),
 ("glove80", "keymap-drawer + blueutil",
  ["bin/dotfiles-glove80", "lib/glove80-private-log.rb"], 60, "keep the slot-memory glue"),
 ("observability", "osquery scheduled queries / macmon",
  ["bin/dotfiles-load-sampler", "launchagents/com.dotfiles.load-sampler.plist.tmpl"], 20, ""),
 ("company-overlay", "second chezmoi source + .chezmoidata layering + git signed tags",
  ["bin/dotfiles-plugin", "lib/plugin.sh", "lib/plugin-signers.sh", "lib/plugin-signer-write.pl", "lib/plugin-capabilities.sh", "lib/plugin-sandbox-runner.sh"], 250,
  "requires adaptation: verified for data layering, files still need one owner"),
]

# Rows whose replacement behavior a fixture in fixtures.sh ran (upstream -> fixture).
# Every other row rests on docs only.
VERIFIED_BY = {
    "osquery preferences table, generated from data/macos-defaults.json": "F1",
    "osquery launchd table": "F1",
    "pueue (group heavy, parallel N)": "F2",
    "second chezmoi source + .chezmoidata layering + git signed tags": "F3, F5",
}

# Extra rows only plan A (nix-darwin + home-manager) retires.
PLAN_A_EXTRA = [
 ("system-defaults", "nix-darwin system.defaults + CustomUserPreferences",
  ["macos.sh", "macos-apps.sh", "macos-visual.sh", "macos-trackpad.sh", "lib/apply-defaults.sh", "bin/dotfiles-defaults-preview", ".chezmoiscripts/run_onchange_macos.sh.tmpl"], 120, "data JSON converts to Nix attrs"),
 ("launchd", "nix-darwin launchd.user.agents / home-manager launchd.agents",
  [".chezmoiscripts/run_onchange_launchagents.sh.tmpl", "bin/dotfiles-reload-launchagents", "lib/launchagent-args.sh", "lib/launchctl-timeout.sh"], 60, "plist templates become attrs"),
 ("install-backup", "nix-darwin homebrew module + home-manager backupFileExtension + generations",
  [".chezmoiscripts/run_onchange_brew.sh.tmpl", "lib/brew-cask-adoption.sh", "lib/apply-state.sh", "bin/dotfiles-uninstall"], 80, "Brewfile becomes homebrew.brews/casks"),
 ("company-overlay", "flake inputs (company flake imports the public base)",
  ["lib/plugin-extensions.sh", ".chezmoiscripts/run_after_plugin-extensions.sh"], 40, "documented, not run here"),
]

def run(rows, label):
    rem = add = vnet = 0
    print(f"\n{label}")
    print(f"{'feature':18} {'removed':>7} {'added':>5} {'net':>6} {'fixture':>7}  upstream")
    for feat, up, files, added, note in rows:
        r = sum(n(f) for f in files)
        missing = [f for f in files if not glob.glob(f)]
        if missing:
            sys.exit(f"missing file in map: {missing}")
        rem += r; add += added
        fx = VERIFIED_BY.get(up, "-")
        if fx != "-":
            vnet += r - added
        print(f"{feat:18} {r:7} {added:5} {r-added:6} {fx:>7}  {up}")
    print(f"{'TOTAL':18} {rem:7} {add:5} {rem-add:6}")
    return rem, add, vnet

def main():
    b = run(PLAN_B, "Plan B: chezmoi + Homebrew Bundle + topgrade + osquery + pueue")
    a = run(PLAN_A_EXTRA, "Plan A extra: nix-darwin + home-manager on top of plan B rows")
    base = common.count_lines(common.owned_files())
    print(f"\nbaseline: {base} owned runtime lines at {common.ANCHOR}")
    for name, (r, ad, _) in (("B", b), ("A", (b[0] + a[0], b[1] + a[1], 0))):
        print(f"plan {name}: removed {r} ({100*r/base:.1f}%), net {r-ad} lines = {100*(r-ad)/base:.1f}% of {base}")
    print(f"plan B, fixture-verified rows only: net {b[2]} lines = {100*b[2]/base:.1f}% of {base}")


if __name__ == "__main__":
    main()
