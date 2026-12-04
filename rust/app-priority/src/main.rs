//! Candidate command; the installed shell remains active until qualification.
use std::ffi::OsStr;
use std::os::unix::ffi::OsStrExt;
use std::path::PathBuf;
use std::process::{Command, Stdio};

mod platform;
#[cfg(target_os = "macos")]
mod selector;

trait Backend {
    fn find(&mut self, query: &OsStr, full: bool) -> Vec<u32>;
    /// Move a process out of the darwin background band. There is no
    /// demote method on purpose: this job must never slow a process down.
    fn lift(&mut self, pid: u32);
}

/// Per-step wall time and call counts. Printed to stderr only when
/// `DOTFILES_APP_PRIORITY_TRACE` is set; the run owns it (per-run scope).
#[derive(Default)]
struct Trace { find: (u32, u128), lift: (u32, u128), pgrep_fallbacks: u32 }
impl Trace {
    fn time<T>(slot: &mut (u32, u128), work: impl FnOnce() -> T) -> T {
        let start = std::time::Instant::now();
        let result = work();
        slot.0 += 1;
        slot.1 += start.elapsed().as_micros();
        result
    }
    fn report(&self) {
        let step = |name: &str, slot: (u32, u128)| format!("{name}={} total={}.{:03}ms", slot.0, slot.1 / 1000, slot.1 % 1000);
        eprintln!("app-priority-trace {} {} pgrep_fallbacks={}",
            step("find", self.find), step("lift", self.lift), self.pgrep_fallbacks);
    }
}

#[derive(Default)]
struct System {
    trace: Trace,
    #[cfg(target_os = "macos")]
    snapshot: Option<Option<selector::Snapshot>>,
    #[cfg(target_os = "macos")]
    identities: Option<(std::collections::BTreeMap<u32, selector::Identity>, std::ffi::OsString, bool)>,
}
impl Backend for System {
    fn find(&mut self, query: &OsStr, full: bool) -> Vec<u32> {
        let mut slot = self.trace.find;
        let result = Trace::time(&mut slot, || self.find_inner(query, full));
        self.trace.find = slot;
        result
    }
    fn lift(&mut self, pid: u32) {
        let mut slot = self.trace.lift;
        Trace::time(&mut slot, || if self.current(pid) { platform::lift(pid); });
        self.trace.lift = slot;
    }
}
impl System {
    fn find_inner(&mut self, query: &OsStr, full: bool) -> Vec<u32> {
        #[cfg(target_os = "macos")]
        {
            let snapshot = self.snapshot.get_or_insert_with(|| selector::Snapshot::take().ok());
            if let Some(Ok(found)) = snapshot.as_ref().map(|snapshot| snapshot.find(query, full)) {
                let pids = found.keys().copied().collect();
                self.identities = Some((found, query.to_owned(), full));
                return pids;
            }
            self.identities = None;
        }
        self.trace.pgrep_fallbacks += 1;
        Command::new("pgrep").arg(if full { "-f" } else { "-x" }).arg(query)
            .stdin(Stdio::null()).stderr(Stdio::null()).output().ok()
            .map(|out| out.stdout.split(|b| *b == b'\n')
                .filter_map(|line| std::str::from_utf8(line).ok()?.parse::<u32>().ok())
                .filter(|pid| *pid > 0).collect()).unwrap_or_default()
    }
}
impl System {
    fn current(&self, pid: u32) -> bool {
        #[cfg(target_os = "macos")]
        if let Some((identities, query, full)) = &self.identities {
            return identities.get(&pid).is_some_and(|identity| selector::same(pid, *identity, query, *full));
        }
        let _ = pid;
        true
    }
}

/// Lift every matching process out of the darwin background band.
/// This job never demotes a process: it only undoes throttling.
fn apply<B: Backend>(backend: &mut B, name: &OsStr, full: bool) {
    for pid in backend.find(name, full) { backend.lift(pid); }
}

fn custom<B: Backend>(backend: &mut B, bytes: &[u8]) {
    for raw in bytes.split_inclusive(|b| *b == b'\n').filter(|line| line.ends_with(b"\n")) {
        let line = raw.split(|b| *b == b'#').next().unwrap_or_default();
        let line = line.strip_suffix(b"\n").unwrap_or(line);
        let start = line.iter().position(|b| *b != b' ').unwrap_or(line.len());
        let end = line.iter().rposition(|b| *b != b' ').map_or(start, |p| p + 1);
        let line = &line[start..end];
        if !line.is_empty() {
            apply(backend, OsStr::from_bytes(line), line.contains(&b'*') || line.contains(&b'.'));
        }
    }
}

/// Work apps, AI apps, agent CLIs, model servers, and dev tools.
/// Matched by exact process name.
const APPS: &[&str] = &[
    "Slack", "Google Chrome", "Microsoft Outlook",
    "ghostty", "Terminal", "iTerm2", "wezterm-gui", "kitty", "alacritty", "Warp",
    "WebStorm", "Code", "Cursor", "zed", "Xcode",
    "Orca", "Orca Agents", "orca-provider-exec", "Claude", "ChatGPT", "Codex",
    "claude", "codex", "opencode", "ollama", "Ollama", "LM Studio",
    "bats", "shellcheck", "parallel",
];
/// Matched against the full command line.
const COMMANDS: &[&str] = &[
    "mlx_lm.server", "node_modules/vitest", "node_modules/typescript/bin/tsc", "bats-core", "/biome ",
];

fn defaults<B: Backend>(backend: &mut B) {
    for name in APPS { apply(backend, OsStr::new(name), false); }
    for name in COMMANDS { apply(backend, OsStr::new(name), true); }
}

fn run() -> std::io::Result<()> {
    let home = std::env::var_os("HOME").unwrap_or_default();
    let config = std::env::var_os("XDG_CONFIG_HOME").filter(|v| !v.is_empty())
        .map(PathBuf::from).unwrap_or_else(|| PathBuf::from(home).join(".config"))
        .join("dotfiles/priority-apps.txt");
    let mut backend = System::default();
    if config.is_file() { custom(&mut backend, &std::fs::read(config)?); }
    else { defaults(&mut backend); }
    if std::env::var_os("DOTFILES_APP_PRIORITY_TRACE").as_deref() == Some(OsStr::new("1")) { backend.trace.report(); }
    Ok(())
}

fn main() {
    if !cfg!(target_os = "macos") || std::env::args_os().nth(1).as_deref() != Some(OsStr::new("--apply")) {
        std::process::exit(2);
    }
    #[cfg(target_os = "macos")]
    // SAFETY: set the process locale before the single-threaded command starts.
    unsafe { libc::setlocale(libc::LC_ALL, b"\0".as_ptr().cast()); }
    if run().is_err() { std::process::exit(1); }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    #[derive(Default)]
    struct Fake {
        ids: HashMap<Vec<u8>, Vec<u32>>,
        actions: Vec<(u32, String)>,
    }
    impl Backend for Fake {
        fn find(&mut self, query: &OsStr, full: bool) -> Vec<u32> {
            let mut key = vec![u8::from(full)];
            key.extend_from_slice(query.as_bytes());
            self.ids.get(&key).cloned().unwrap_or_default()
        }
        fn lift(&mut self, pid: u32) { self.actions.push((pid, "foreground".into())); }
    }
    fn key(full: bool, name: &str) -> Vec<u8> {
        let mut result = vec![u8::from(full)];
        result.extend_from_slice(name.as_bytes());
        result
    }
    #[test]
    fn defaults_lift_every_listed_process_in_order() {
        let mut b = Fake::default();
        for (name, pid) in [("Slack", 301), ("claude", 101), ("codex", 201), ("bats", 401), ("ollama", 501)] {
            b.ids.insert(key(false, name), vec![pid]);
        }
        b.ids.insert(key(true, "node_modules/vitest"), vec![601]);
        defaults(&mut b);
        let expected = [(301,"foreground"),(101,"foreground"),(201,"foreground"),
            (501,"foreground"),(401,"foreground"),(601,"foreground")];
        assert_eq!(b.actions, expected.into_iter().map(|(pid, action)| (pid, action.to_owned())).collect::<Vec<_>>());
    }
    #[test]
    fn custom_list_keeps_comments_patterns_and_incomplete_line() {
        let mut b = Fake::default();
        b.ids.insert(key(false, "Slack"), vec![1]);
        b.ids.insert(key(true, "node.*runner"), vec![2]);
        b.ids.insert(key(false, "Google Chrome"), vec![3]);
        custom(&mut b, b" Slack # comment\nnode.*runner\n# skip\nSlack");
        assert_eq!(b.actions, vec![(1,"foreground".into()), (2,"foreground".into())]);
    }

    #[test]
    fn defaults_never_demote_any_process() {
        let mut backend = Fake::default();
        let mut pid = 0;
        for name in APPS { pid += 1; backend.ids.insert(key(false, name), vec![pid]); }
        for name in COMMANDS { pid += 1; backend.ids.insert(key(true, name), vec![pid]); }
        defaults(&mut backend);
        assert_eq!(backend.actions.len(), pid as usize);
        assert!(backend.actions.iter().all(|(_, action)| action == "foreground"), "{:?}", backend.actions);
    }

    #[test]
    fn agents_stay_interactive_under_any_parent() {
        // Orca, launchd, or no known app: the parent no longer matters.
        for parent in ["/Applications/Orca.app/Contents/MacOS/orca-provider-exec\n", "launchd\n", ""] {
            for agent in ["claude", "codex"] {
                let mut backend = Fake::default();
                backend.ids.insert(key(false, agent), vec![101]);
                let _ = parent; // parent is never inspected any more
                defaults(&mut backend);
                assert_eq!(backend.actions, vec![(101, "foreground".into())]);
            }
        }
    }

    #[test]
    fn ai_apps_and_dev_tools_are_listed() {
        for name in ["Orca", "orca-provider-exec", "Claude", "ChatGPT", "Codex", "claude", "codex",
            "opencode", "ollama", "LM Studio", "ghostty", "Code", "Cursor", "zed", "Xcode", "WebStorm"] {
            assert!(APPS.contains(&name), "{name} missing");
        }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn priority_action_child() {
        use std::io::{BufRead, Write};
        if std::env::var_os("DOTFILES_ACTION_CHILD").is_none() { return; }
        unsafe extern "C" {
            static mach_task_self_: u32;
            fn getpriority(which: i32, who: u32) -> i32;
            fn task_policy_get(task: u32, flavor: i32, policy: *mut i32,
                count: *mut u32, get_default: *mut i32) -> i32;
        }
        println!("POLICY_READY");
        std::io::stdout().flush().unwrap();
        for line in std::io::stdin().lock().lines() {
            assert_eq!(line.unwrap(), "state");
            let mut qos = [0; 2];
            let mut count = 2;
            let mut default = 0;
            // SAFETY: the output pointers are valid and both queries target this child.
            let status = unsafe { task_policy_get(mach_task_self_, 9, qos.as_mut_ptr(), &mut count, &mut default) };
            let background = unsafe { getpriority(4, 0) };
            assert!(status == 0 && count == 2 && background >= 0);
            println!("POLICY_STATE {background},{},{},{default}", qos[0], qos[1]);
            std::io::stdout().flush().unwrap();
        }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn cross_process_policy_matches_on_owned_children() {
        use std::io::{BufRead, BufReader, Write};
        use std::process::{Child, ChildStdout};
        struct ChildOwner { child: Child, output: BufReader<ChildStdout> }
        impl ChildOwner {
            fn spawn() -> Self {
                let mut child = Command::new(std::env::current_exe().unwrap())
                    .args(["--exact", "tests::priority_action_child", "--nocapture"])
                    .env("DOTFILES_ACTION_CHILD", "1").stdin(Stdio::piped())
                    .stdout(Stdio::piped()).stderr(Stdio::null()).spawn().unwrap();
                let mut output = BufReader::new(child.stdout.take().unwrap());
                let mut line = String::new();
                loop {
                    line.clear();
                    assert!(output.read_line(&mut line).unwrap() > 0, "owned child did not start");
                    if line.contains("POLICY_READY") { break; }
                }
                Self { child, output }
            }
            fn state(&mut self) -> String {
                let input = self.child.stdin.as_mut().unwrap();
                input.write_all(b"state\n").unwrap();
                input.flush().unwrap();
                let mut line = String::new();
                loop {
                    line.clear();
                    assert!(self.output.read_line(&mut line).unwrap() > 0, "owned child state unavailable");
                    if let Some((_, state)) = line.split_once("POLICY_STATE ") { return state.trim().to_owned(); }
                }
            }
            fn finish(mut self) -> bool {
                self.child.stdin.take();
                self.child.wait().is_ok_and(|status| status.success())
            }
        }
        impl Drop for ChildOwner {
            fn drop(&mut self) { self.child.stdin.take(); let _ = self.child.wait(); }
        }
        let mut reference = ChildOwner::spawn();
        let mut native = ChildOwner::spawn();
        let reference_pid = reference.child.id();
        let native_pid = native.child.id();
        // Throttle both owned children with the system tool, then lift one
        // with taskpolicy -B and one with the native lift: states must match.
        for pid in [reference_pid, native_pid] {
            // SAFETY: scalar inputs; both PIDs are owned children of this test.
            // Test-only setup: the shipped binary has no way to do this.
            let rc = unsafe { libc::setpriority(libc::PRIO_DARWIN_PROCESS, pid as libc::id_t, libc::PRIO_DARWIN_BG) };
            assert_eq!(rc, 0, "test setup throttle failed");
        }
        // `ps` PRI 4 is the darwin background band; 31 is the normal band.
        let pri = |pid: u32| String::from_utf8(Command::new("/bin/ps").args(["-o", "pri=", "-p", &pid.to_string()])
            .stdin(Stdio::null()).stderr(Stdio::null()).output().unwrap().stdout).unwrap().trim().to_owned();
        assert_eq!(pri(native_pid), "4", "setup did not throttle");
        let status = Command::new("/usr/sbin/taskpolicy").args(["-B", "-t", "0", "-l", "0", "-p", &reference_pid.to_string()])
            .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).status().unwrap();
        assert!(status.success(), "reference lift failed");
        platform::lift(native_pid);
        assert_ne!(pri(native_pid), "4", "native lift left the process throttled");
        assert_eq!(pri(reference_pid), pri(native_pid), "native lift differs from taskpolicy -B");
        assert_eq!(reference.state(), native.state(), "owned child policy differs");
        assert!(reference.finish());
        assert!(native.finish());
    }
}
