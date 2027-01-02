# Start local-only Netdata at system boot (owner password, once)

**Why a person is needed:** starting a service at **system boot** (before any
user logs in) requires a LaunchDaemon in `/Library/LaunchDaemons/`, owned by
`root:wheel`. Writing there and bootstrapping the `system` domain require
`sudo`, which agents never run (`AGENTS.md` § Gotchas: "`sudo` ... need a human
terminal").

**Safety contract (issue #1389):**

- The daemon runs as **your unprivileged user** (`UserName` in the plist), never
  `root`. That is why executing Homebrew's `/opt/homebrew/sbin/netdata` from a
  system daemon crosses no privilege boundary, and why no recursive `chown` is
  needed: metrics and logs live in `~/.local/share/netdata` and
  `~/.local/state/netdata`.
- `dotfiles apply` writes the loopback-only config **before** any start, both
  to `~/.config/netdata/netdata.conf` and to Homebrew's default
  `etc/netdata/netdata.conf`, plus `.opt-out-from-anonymous-statistics` in both
  config directories and `[registry] enabled = no` with an empty announce URL.
  Apply stops if it finds persisted claim settings. It saves any differing
  Homebrew config beside the original and any user-level Homebrew plist under
  `~/.local/share/dotfiles/retired-launchagents/`. Even an accidental
  manual or `brew services` start binds only to `127.0.0.1`, refuses
  management/streaming/claim calls, drops to your user, and sends no telemetry
  or crash reports. The Homebrew bottle serves the read-only charts/data HTTP
  API (`/api/v1/charts`, `/api/v1/data`); it does not include the web dashboard.
  Allow lists must say `localhost`: Netdata gives a `127.0.0.1` client that name,
  so an IP there refuses every reader. The bind address stays `127.0.0.1`.
- A config change needs no password: apply stops a boot daemon that is older
  than its config, and `KeepAlive` starts it again.
- Updates arrive through normal Homebrew upgrades (`brew upgrade netdata`).
  Netdata's self-updater is not installed by Homebrew.
- `load-sampler` and `pmset-drift-watch` stay enabled until Netdata proves
  equivalent history after a reboot. `pmset-drift-watch` also records power
  settings changes (`pmset -g custom` diffs and the processes alive at that
  moment), which Netdata does not collect.

## Numbered steps (run in your own Terminal)

You can print these steps any time with `dotfiles-netdata-setup --boot-steps`.

1. Install Netdata and write the loopback-only config and rendered plist:
   ```bash
   dotfiles apply
   ```
2. Install the root-owned LaunchDaemon definition (it runs Netdata as your
   user, not root):
   ```bash
   sudo install -o root -g wheel -m 644 \
     "$HOME/.local/share/dotfiles/netdata/com.dotfiles.netdata.plist" \
     /Library/LaunchDaemons/com.dotfiles.netdata.plist
   ```
3. If you previously enabled Homebrew's service (`brew services` or
   `sudo brew services`), remove it so only one Netdata runs:
   ```bash
   sudo launchctl bootout system/homebrew.mxcl.netdata 2>/dev/null || true
   if [ -f /Library/LaunchDaemons/homebrew.mxcl.netdata.plist ]; then
     backup=$(sudo mktemp -d /Library/LaunchDaemons/.netdata-retired.XXXXXX) &&
       sudo mv /Library/LaunchDaemons/homebrew.mxcl.netdata.plist "$backup/" &&
       printf 'Saved Homebrew plist to %s\n' "$backup"
   fi
   ```
4. On updates, unload the existing daemon if it is loaded. If bootout fails,
   resolve the error before continuing.
   ```bash
   if sudo launchctl print system/com.dotfiles.netdata >/dev/null 2>&1; then
     sudo launchctl bootout system/com.dotfiles.netdata
   fi
   ```
5. Start Netdata in the system context now (it also starts at every boot):
   ```bash
   sudo launchctl bootstrap system /Library/LaunchDaemons/com.dotfiles.netdata.plist
   ```
6. Verify loopback listeners, unprivileged runtime, charts API, freshness,
   and overhead:
   ```bash
   dotfiles-netdata-setup --verify
   dotfiles doctor --module resilience
   ```
7. After your next reboot (and again after 24 hours), confirm history survived
   and covers at least 24 hours:
   ```bash
   dotfiles-netdata-setup --verify
   ```

## What the verification checks

- **Runtime user**: `netdata` runs as your user, never `root`.
- **Binary ownership**: `sbin/netdata` is owned by you (or root) and is not
  group- or world-writable.
- **Listeners**: every TCP `LISTEN` socket in the Netdata process tree is on
  `127.0.0.1` (or `[::1]`); any `*:19999` / `0.0.0.0` / LAN address fails.
- **Charts API**: `http://127.0.0.1:19999/api/v1/charts` answers and contains
  `system.cpu`, `system.load`, `system.ram`, swap (`system.swap` / `mem.swap`),
  and at least one `disk.*` / `disk_space.*` chart.
- **Freshness**: the latest `system.cpu` sample is at most 15 seconds old.
- **History**: `--verify` reports the retained `system.cpu` history window.
  It prints `24h+ history retained` when the window reaches 24 hours.
  Tier 0 keeps 2 days at 1-second resolution on disk.
- **Reboot survival**: `--verify` prints `history survived the last reboot`
  when the oldest `system.cpu` point predates the boot time and the boot time
  is positive and no later than the current time. On macOS, the boot time
  comes from the `sec` field in `kern.boottime`. If the boot time is missing,
  malformed, or in the future, the verifier prints `reboot survival unconfirmed`
  separately from the retention result.
- **Overhead**: prints combined CPU % and RSS MB across Netdata and its
  plugin children (`apps.plugin`).

## Pivot

If Netdata cannot run safely at boot on this macOS version, keep the current
`dotfiles-load-sampler` (do not add a custom replacement watcher), and record
the macOS version and launchd error in #1389.

## Undo

```bash
sudo launchctl bootout system/com.dotfiles.netdata
sudo rm -f /Library/LaunchDaemons/com.dotfiles.netdata.plist
```
