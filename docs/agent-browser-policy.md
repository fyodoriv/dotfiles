# agent-browser attach-first policy

This text moved here from `AGENTS.md` so the always-loaded file stays short. `AGENTS.md` keeps a summary and links here. The text is unchanged.

## agent-browser attach-first policy

At most three browsers run on this Mac. Zero is fine.

| Browser | How agents use it |
|---------|-------------------|
| The user's own Chrome | Agents never use it unless the user says so. The ChromeWork link router keeps links there. |
| One agents Chrome: `com.dotfiles.agent-browser-chrome`, CDP port `9223` | The user signs in once. Agents share it in their own tabs and share its cookies. This is the default. |
| One temporary browser: `temp-browser`, CDP port `9230` | For disposable or bot sign-ins. Each use starts with a fresh profile, deleted after use, like incognito. One agent at a time holds it. |

Colors tell them apart: the agents Chrome is bright orange (`#FF6D00`, profile `🟧 AGENTS (SSO)`), the temp browser is magenta (`#D500F9`, profile `🟪 TEMP BOT`), and the user's own Chrome keeps its own theme.

The old `chrome-debug` (9222), `debug-chrome` (9224), and `tooling-chrome` (9225) agents are retired. `dotfiles apply` unloads and deletes them (orphan unload), and the doctor check `agent-browser.no_retired_chromes` removes any copy left behind.

`~/.agent-browser/config.json` sets `"cdp": "9223"` (chezmoi `private_dot_agent-browser/modify_config.json`, other keys kept). So agent-browser attaches to the agents Chrome by default. When that Chrome is down, agent-browser fails. It does not start its own browser. Start it with `~/.agent-browser/ensure-chrome.sh`. That script asks the port several times first and never restarts a running Chrome, so open tabs stay.

### The temporary browser

```bash
port="$(temp-browser acquire --headed --owner "$AGENT_BROWSER_SESSION" --reason "bot sign-in")"
agent-browser --cdp "$port" open https://example.com
temp-browser status                                  # holder, reason, pid, lease expiry
temp-browser release --owner "$AGENT_BROWSER_SESSION"  # stops the browser, deletes the profile
```

- The lock is a directory under `~/.local/state/temp-browser/lock` (`mkdir` is atomic). It records the owner, the reason, the browser PID and start time, the port, the profile, and the lease expiry (default 1 hour, `TEMP_BROWSER_LEASE_SECONDS`).
- A second agent is refused (exit 3) with the holder's name and reason. Add `--wait` to poll instead; `--timeout <seconds>` changes the default 30-second limit. It prints the holder once and exits 3 only after that limit.
- An expired lease or a browser that exited is discarded (browser stopped, profile deleted) and taken over. Cleanup checks the PID and start time before each signal. A changed or unreadable start time prevents signaling. For older leases with no start file, the browser command must contain the exact `--user-data-dir` argument for that lease. Cleanup renames the old lock aside atomically so it cannot delete a new owner's lock. Acquirer and cleanup PIDs make interrupted initialization and cleanup recoverable; live owners stay protected. After 10 seconds, acquisition can remove an empty lock left before the first write.
- If a new browser has no readable start time, acquisition sends TERM to the just-launched PID and frees the lock. With readiness checks enabled, acquisition fails if the CDP port already answers before launch. If a launch lost its PID, cleanup keeps the profile while the port recorded in the lock still answers, even when the next caller requests a different port.
- The same owner can acquire again; that renews the lease and prints the port. A headed request refuses to reuse a headless or older unrecorded-mode lease. Release your lease, then acquire with `--headed`.
- By default, the browser runs `--headless=new` in the background. It never raises or focuses a window.
- `acquire --headed` starts a visible window for passkey, hardware-key, or other sign-ins. `TEMP_BROWSER_HEADED=1` selects the same mode. It launches with `open -g -n -a`: a new instance, kept in the background. It never activates or raises a window; you bring it forward yourself. Headless acquire prints a warning on stderr; stdout stays the CDP port.
- Built-in headed and headless launches pass `--use-mock-keychain` and `--password-store=basic`. A fresh profile must not open the owner's macOS keychain or show a missing-keychain prompt. Custom launch hooks must supply the same isolation.
- `TEMP_BROWSER_LAUNCH=<cmd>` replaces the launch. temp-browser runs `<cmd> <profile> <port>` with the selected mode in `TEMP_BROWSER_HEADED`. The command must honor that mode, start a browser with that profile and CDP port, and print its pid on the last stdout line. temp-browser records that pid and mode in the per-user on-disk lock and stops it on release. Release or stale-lock cleanup deletes the mode with the lease. The hook must not raise or focus a window.
- Calls that need isolation (`--session-name`, `--profile`, `--extension`) go to the temporary browser through this lock. The `home/zshrc.ai-tools` wrapper hands them to `bin/agent-browser-temp-route`. It takes the lock and runs `agent-browser --cdp <temp port> ...`.
  - For a visible sign-in window, use `agent-browser --session-name s1 --headed open https://example.com`. The router passes `--headed` to `temp-browser acquire`. The window opens in the background.
  - Owner: the `--session-name` value, else `$AGENT_ID`, else `$AGENT_BROWSER_SESSION`. With none, the call fails (exit 2).
  - Reason: `$AGENT_BROWSER_TEMP_REASON`, default `isolated agent-browser session`.
  - Held by another agent: the call fails (exit 3) and prints the holder and the reason. agent-browser does not run.
  - `--profile <dir>` is dropped, because the temporary browser always starts with a fresh profile.
  - Only the `close` command releases the lock. A form value of `close` keeps the session. If an unknown option or optional value makes the command unclear, the lease stays in place until it expires.

### 1Password in the agent browsers

The agents Chrome and the temporary browser get the 1Password extension with no click. `bin/agent-browser-1password` does it in two steps.

1. `seed <user-data-dir>` runs before Chrome starts. It writes `<user-data-dir>/External Extensions/aeblfdkhhhdcdjpifhhbdiojplfjncoa.json` with the Chrome Web Store update URL. Chrome then installs 1Password at its next start and keeps it up to date. It also copies `com.1password.1password.json` from the NativeMessagingHosts folder of your own Chrome into `<user-data-dir>/NativeMessagingHosts`, so the extension can reach the 1Password desktop app.
2. `enable <cdp-port>` runs beside the started Chrome. Chrome installs an external extension turned off. `enable` waits for the CDP port (30 s) and for the install (120 s). It then turns the extension on from a background `chrome://extensions/` tab and closes that tab. It never raises or focuses a window.

- The agents Chrome: `bin/dotfiles-quit-relay` runs both steps at every start of a Chrome that has `--user-data-dir` and a CDP port. A failure only logs to the Chrome log. The relay keeps each child PID and start time for its own lifetime. It checks both before signaling Chrome, the watcher or either helper. If it cannot verify the watcher, the relay exits without waiting for it. The watcher checks for relay exit every five seconds.
- The temporary browser: `temp-browser acquire` seeds the fresh profile, and runs `enable` in the background after CDP answers. The result goes to `~/.local/state/temp-browser/1password.log`. Each lease downloads the extension again (about 4 s, measured 2026-12-20), so `acquire` does not wait for it. A `TEMP_BROWSER_LAUNCH` hook gets the same seeded profile.
- Both steps do nothing when your own Chrome has no 1Password manifest (1Password is not set up on this Mac), or with `AGENT_BROWSER_1PASSWORD=0`.
- Chrome installs nothing from External Extensions with `--disable-background-networking`, `--disable-component-update`, `--disable-default-apps` or `--disable-extensions` (checked with Chrome 159). The agents Chrome LaunchAgent no longer passes `--disable-background-networking`. `tests/agent-browser-1password.bats` keeps these flags out of the launches.
- Headless Chrome (`--headless=new`) installs and loads the extension too.
- The extension starts locked. A person unlocks 1Password in the desktop app; agents never type the account password.

### Exit code contract

Wrappers can rely on these codes for `temp-browser`, `agent-browser-temp-route`, and `agent-tab`:

| Code | Meaning |
|------|---------|
| 0 | OK |
| 1 | Error (browser did not start, Chrome not reachable, tab not tracked, page command failed, `health` found tabs that do not answer) |
| 2 | Usage error |
| 3 | Busy: another owner holds the lock or the tab. The holder and the reason go to stderr. Wait, or pick another resource. For `agent-tab`: a page command (`text`, `eval`, `nav`, `shot`) on a tab you do not own or whose lease expired, or `clear-cookies` while a live-lease tab uses that site (stderr lists the blocking tabs). |

`tests/temp-browser.bats` and `tests/agent-tab.bats` pin `exit 3`.

### Tab leases in the agents Chrome: `agent-tab`

Agents share the agents Chrome (9223). `agent-tab` records who owns each tab, so agents never close each other's tabs.

```bash
tab="$(agent-tab open --owner "$AGENT_ID" --reason "check dashboard" https://example.com)"
agent-tab list                                   # id, owner, live/expired, expiry, reason, url
agent-tab renew --owner "$AGENT_ID" --lease 1800 "$tab"
agent-tab close --owner "$AGENT_ID" "$tab"
# When the next step requires proof that this exact target is gone:
agent-tab close-verified --owner "$AGENT_ID" "$tab"

export AGENT_TAB_OWNER="$AGENT_ID"              # default for --owner
agent-tab text "$tab"                            # page text
agent-tab eval "$tab" 'document.title'           # value of a JS expression
agent-tab eval "$tab" - < script.js              # a large script, from stdin
agent-tab nav "$tab" https://example.com/next
agent-tab shot "$tab"                            # prints the PNG path
agent-tab upload "$tab" ./file.pdf                # file into input[type=file]; --selector <css> to pick;
                                                 # refuses key, keychain, and credential files unless --force
agent-tab health [--fix]                         # tabs that do not answer
agent-tab clear-cookies example.com              # one site's cookies
agent-tab window                                 # one background window if Chrome has none
```

- Pass the URL to `open` as one quoted argument, for example `'https://example.com/a%3Fb?c=d%26e#/route'`. It preserves existing escapes and the fragment. You do not need to encode the URL again.
- Records live in `~/.local/state/agent-tab/tabs.json`. Writers wait up to five seconds for a kernel lock on `tabs.lock` and replace the record file atomically. The kernel releases the lock when the last writer descriptor closes, including on restart. An old `lock` directory has no effect.
- If Chrome refuses a close, `agent-tab` keeps the lease unless Chrome's tab list confirms the target is gone. Retry the same tab ID when Chrome responds.
- Use `close-verified` when a close acknowledgement is insufficient. Only the
  recorded owner can use it, even after expiry. It removes the lease only when
  a valid tab list confirms the exact target is absent. If verification fails,
  the lease stays in place and the command exits nonzero. Retry the same ID.
- A successful Chrome close reply acknowledges the request. A caller that needs proof of removal must also check that the target is absent from Chrome's tab list before reporting completion.
- `open` prints only the new tab's ID (#917). It reads Chrome's tab list first. If Chrome hands back the ID of a tab that was already open, `open` exits 1, saves no lease, and leaves that tab alone. If the new tab shows another site, `open` closes it, saves no lease, and exits 1. A blank loading page, a subdomain, and a sign-in page whose URL names the requested host (an SSO redirect) all pass.
- If opening a tab fails to save its lease, `agent-tab` tries to close that exact tab. If it cannot confirm closure, the error includes the tab ID and whether it could retain the lease. Treat this as an incomplete open.
- Each successful `shot` prints its own PNG path. Later captures leave earlier files in place.
- `open` uses CDP `PUT /json/new`; `close` uses `/json/close/<id>`. Neither raises a window.
- Default lease is 1 hour (`--lease`, `AGENT_TAB_LEASE_SECONDS`).
- Closing or renewing another owner's tab with a live lease exits 3 and prints the holder and the reason. After the lease expires, anyone can close it.
- `text`, `eval`, `nav`, and `shot` work only for the owner with a live lease. Others get exit 3. An owner with an expired lease gets exit 3 too: run `renew` first. They send one CDP call over the tab's websocket (Node built-in `WebSocket`) and never raise a window.
- `eval` has no size limit of its own: the script reaches node on stdin, never in argv (#270). A script of `-` is read from stdin, so a file of megabytes goes in one call. A failed CDP call prints one `agent-tab: cdp <method>: <cause>` line (for example `websocket closed before the answer (code 1006)`) before `eval failed in tab`.
- `shot` writes PNGs to `~/apps/agent-scratch/screenshots/` (`AGENT_TAB_SHOT_DIR`).
- `health` first checks that Node can use WebSocket (Node 22 or newer). If the probe cannot run, it prints one reason and exits 1 before contacting Chrome, even with `--fix`.
- `health` evaluates `1` in every page tab and lists the ones that do not answer (exit 1). `--fix` reloads them. If a reload does not help, it closes the tab only when no live lease owns it; a leased tab is kept and its holder printed.
- `window` makes sure Chrome has a window (#911). A `--silent-launch` Chrome starts with none, and then a tab opened over CDP fails or opens a foreground window that takes focus. If Chrome has no page, `window` opens one with CDP `Target.createTarget` (`newWindow`, `background`), so the window opens behind the others. Its page URL is `about:blank#agent-tab-window`, so the stray-target check and `agent-browser-reap-strays` leave it alone. If Chrome already has a page, it does nothing. `bin/dotfiles-quit-relay` runs `agent-tab-window <port>` at every start of a `--silent-launch` Chrome with a CDP port: it waits up to 30 s (`AGENT_TAB_WINDOW_WAIT`) for `/json/version`, then runs `agent-tab window`. If CDP never answers, the helper exits 1 and logs to the Chrome log; Chrome keeps running.
- `clear-cookies <domain>` deletes the cookies of that domain and its subdomains. If any live-lease tab is on that site, it exits 3 and lists the blocking tabs. Tabs with an expired lease do not block.

The `home/zshrc.ai-tools` wrapper routes normal operator calls and dotfiles-assigned agent sessions to `agent-browser --cdp 9223` when the dashboard Chrome is reachable. Launchd Chromes run `--headless=new` so CDP tab create never opens a GUI window. After agent-browser, the wrapper logs suspected focus steals to `~/.local/share/dotfiles/logs/focus-steal.log` only — it never hides Chrome or `osascript activate`s another app (both can switch Spaces). Use `--headed` or `AGENT_BROWSER_ALLOW_FOCUS=1` when you want Chrome to stay frontmost for SSO. Preserve tab safety with per-agent daemons plus own-tab discipline: open your own tab, act only on tabs you opened, and close extra tabs at task end.

The managed agents Chrome is `RunAtLoad` only, not `KeepAlive`: if the operator quits Chrome for logout/shutdown, launchd and `dotfiles doctor --fix` must not reopen it. Agents attach when it is available; otherwise they fail, or use the temporary browser.

This Chrome runs the real `Google Chrome.app`, so macOS registers them as `com.google.Chrome`. With your own Chrome closed, a Dock click, Cmd-Tab, or `open -a "Google Chrome"` can bring a headless one to the front. It has no window, so Chrome looks stuck. `com.dotfiles.chrome-dock-guard` (`bin/dotfiles-chrome-dock-guard`, source `lib/chrome-dock-guard.swift`) watches the frontmost app and hands that click to your own Chrome: it raises it, or starts it with `open -n -a`. A headless Chrome turns frontmost without posting `didActivateApplicationNotification`, so the guard observes `NSWorkspace.frontmostApplication` too. It hands off only when that agent Chrome has no on-screen window. A headed agent Chrome (for example one left open so you can finish a sign-in) keeps focus. A guard started early in login can stay alive but get no more workspace events (2026-10-25: two days deaf, Dock clicks did nothing). Every 15 s it re-reads the frontmost app and the front window owner: if a windowless agent Chrome is in front, it hands off right away (`self-check found windowless automation Chrome ... handing off`), so a missed event heals without a restart. It exits 75 (and launchd starts a fresh guard after `ThrottleInterval` 30 s) only when the window server reports a front window owner while `NSWorkspace.frontmostApplication` is missing twice in a row. Earlier builds restarted whenever the front window owner changed without an activation event; Space switches, Cmd-`, and minimize/close changes caused 11 false exit-75 restarts on 2026-12-20 (crossing PR #320's >10/day pivot), so window-only changes no longer restart the guard. It never terminates, hides, or quits any Chrome. At start it also hands off an agent Chrome that is already in front. To debug a guard that logs nothing, run a second copy with `DOTFILES_CHROME_DOCK_GUARD_DEBUG=1 ~/.local/share/dotfiles/bin/chrome-dock-guard`, then `open -a "Google Chrome"`: if the copy logs the activation and the LaunchAgent does not, the LaunchAgent is deaf. To turn the guard off, run the purpose Chrome headed and set the core option `chrome.dock_guard: false` (plugin `contributes.options`, see [plugins.md](plugins.md)), then `dotfiles apply`. Apply removes the LaunchAgent and the doctor skips its check. With a headless purpose Chrome the guard stays on. Moving the agents to Chrome for Testing would fix this at the source, but it drops their saved logins (different keychain key), so the owner chose the guard (2026-10-18). Manual fix: `open -na "Google Chrome"`.

Do not set `AGENT_BROWSER_PROFILE` to the launchd-owned profile `~/.agent-browser/chrome-profile`. `agent-browser-singleton-preflight` maps only that profile (to `9223`). It refuses the retired `debug-profile` and `tooling-profile` and points at `temp-browser`; no mapping to `9224` or `9225` is left. Chrome ProcessSingleton forwards those launches into the existing browser and creates stray `chrome://newtab` windows; the wrapper delegates such profiles to `agent-browser-singleton-preflight` or refuses. These helpers stay in dotfiles because they encode this repo's launchd profile-to-port contract ([decision](https://github.com/fyodoriv/dotfiles/blob/293cf8af88f4648020c9c2562d1eb855419a2874/docs/plans/replace-relocate-agent-browser-singleton-helpers.md)).

Use the temporary browser only for true isolation, conflicting credentials, or a disposable sign-in. For a visible human sign-in, ask the user; `--session-name` calls now run in the headless temporary browser. Never start another browser on ports `9222`-`9225`.

### Slack drafts: `slack-draft`

Use `slack-draft` to read, clear, count and delete drafts or attach files in a tab you own, through `agent-tab`, so it never takes the user's focus.

```bash
export SLACK_DRAFT_URL=https://<your-workspace>.slack.com/   # set in your shell; never commit it
tab="$(slack-draft open --owner "$AGENT_ID")"
slack-draft attach --owner "$AGENT_ID" "$tab" ./report.pdf
slack-draft attach --owner "$AGENT_ID" "$tab" ./report.pdf --channel C1 --thread 123.000001
slack-draft read --owner "$AGENT_ID" "$tab" C1 123.000001
slack-draft clear --owner "$AGENT_ID" "$tab" C1 123.000001 --yes
slack-draft count  --owner "$AGENT_ID" "$tab" "weekly report" --to Alex
slack-draft delete --owner "$AGENT_ID" "$tab" "weekly report" --to Alex --yes
```

- `count` and `delete` open the Drafts view automatically. A draft matches when its recipient field equals the name and its body holds the text (both sides ignore case, extra spaces, and a leading `@`; non-ASCII names work, but full-width and math-bold look-alikes stay different names). `--to Al` never matches Alexandra.
- `delete` prints the matched drafts before it asks, then deletes only those rows (exact recipient and full body), one per call. If the live list differs from what you confirmed, it deletes nothing more and exits 1. It answers Slack's delete dialog only. Blank text is refused (exit 2), because it would match every draft.
- Slack's list may be virtualized. When a delete cannot be confirmed (the row is still there, its delete dialog is still open, or `agent-tab` failed partway through `--all`), `delete` says "unknown", with the count it did confirm, and exits 1; it never reports a false "deleted 0". Check the tab then.
- `read <tab> <channel> [thread_ts]` and `clear` open Drafts. Use a channel or DM ID. You can replace the channel argument with `--channel <id>`. Omit the timestamp to select only top-level drafts.
- `read` prints a JSON array of `{id,text}` objects. It keeps line breaks and Slack mention tokens such as `<@U1>`, `<!subteam^S1>`, `<#C2>` and `<!here>`.
- When a pipe, file or wrapper captures output, `read` exits 4 before opening Drafts. Pass `--show-text` to allow private JSON in that output. Keep it out of logs. The `clear` preview shows the count and destination in captured output and includes draft text only on a terminal.
- Each `read` or `clear` checks the current page. The visible count must match the list total or every row’s set size. An empty list requires Slack’s empty state because a zero count can appear while rows load. The helper retries busy reads within the deadline without repeating the delete click. Missing or conflicting evidence returns `unknown`. Check the full list in Slack before saving another draft.
- Run `clear` **before** saving a replacement. It asks for confirmation unless you pass `--yes`, deletes all drafts at that destination and reads the list again. If verification fails, inspect Drafts before retrying.
- `attach` uses the current main composer by default. Pass `--channel <id>` to navigate there. Add `--thread <thread_ts>` to upload only in that reply box. If needed, the helper clicks the attachment button. It never submits a message.
- Owner verification is still open. Check the page selectors, mention tokens, thread upload preview and final draft list in a disposable workspace.
- `delete` changes data. It asks first; `--yes` skips the question; with no terminal and no `--yes` it exits 4. Several matches exit 4 unless you pass `--all`.
- `count` and `delete` navigate the owned tab to its workspace Drafts page
  before matching. Readiness, reads, and confirmed deletions share one
  command deadline under 30 seconds (29 seconds plus cleanup). A readiness
  timeout deletes nothing. An interactive confirmation starts a fresh
  execution deadline; `--yes` keeps the original one.
- Delete confirmation stays inside a newly opened draft-delete dialog.
  Known confirm selectors are tried first, then an enabled button whose
  text is exactly `Delete` or `Delete draft`. Existing dialogs and unrelated
  modals are not answered. Expired operations report an unknown outcome
  instead of claiming success.
- The Slack selectors sit in one block at the top of `bin/slack-draft`. `tests/slack-draft.bats` stubs `agent-tab`, so no test touches a real workspace. Check the selectors by hand in a throwaway workspace when Slack changes its markup.

The Slack draft helper resolves its deployed command symlink before finding
`agent-tab`. Each bounded browser call owns a process group; its deadline
kills that group, including children that ignore TERM. Synthetic regressions
prove the CLI handler contract. Slack markup compatibility still needs a
dedicated throwaway-workspace check; issue #399 remains open for that check.
