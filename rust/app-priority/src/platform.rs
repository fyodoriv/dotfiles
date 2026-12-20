//! Lift-only process priority. There is deliberately no way to demote a
//! process here: no background-band set and no nice increase.
use std::process::{Command, Stdio};

/// Move `pid` out of the darwin background band (normal CPU and I/O tiers).
pub fn lift(pid: u32) {
    if pid > i32::MAX as u32 || !cfg!(target_os = "macos") { return; }
    let _ = Command::new("taskpolicy").args(["-B", "-t", "0", "-l", "0", "-p", &pid.to_string()])
        .stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null()).status();
}
