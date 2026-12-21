// chrome-dock-guard: hand the user's Chrome click to the user's Chrome.
//
// The launchd agent Chromes (port 9223, plus the temp-browser) run the real
// Google Chrome.app headless, so macOS registers them as com.google.Chrome.
// A Dock click, Cmd-Tab, or `open -a "Google Chrome"` can then activate one
// of them. It has no window, so Chrome looks stuck.
//
// This watcher listens for app activations (no polling). When an automation
// Chrome becomes active, it activates the user's Chrome, or starts it with
// `open -n -a` when it is not running. It never hides, quits, or touches the
// agent Chromes.
//
// A headed agent Chrome (for example one left open so the user can finish a
// sign-in) has a visible window. It keeps focus; only a windowless one hands
// off.
//
// A watcher started early in login can stay alive but never get another
// workspace event (seen 2026-10-25: two days deaf, Dock clicks ignored). A
// 15 s self-check yields one main-queue turn (so queued activation handlers
// run first), hands off a windowless automation Chrome in place, and exits
// 75 only when the frontmost app changed with zero activation events or
// NSWorkspace lost its frontmost app while the window server has a front
// window, twice in a row. Window-owner-only changes (Spaces, Cmd-`,
// minimize/close) never restart it (11 false restarts on 2026-12-20).
//
// Usage: chrome-dock-guard                          run the watcher (LaunchAgent)
//        chrome-dock-guard --classify ARGV          print "automation" or "user"
//        chrome-dock-guard --decide WINDOWS ARGV    print "hand-off" or "keep"
//        chrome-dock-guard --selfcheck AUTO WIN PREV_FRONT FRONT OWNER EVENTS MISSED
//                                                 print "<ok|heal|restart> <missed>"

import AppKit
import Darwin

let chromeBundleID = "com.google.Chrome"
let chromeAppPath = ProcessInfo.processInfo.environment["DOTFILES_CHROME_APP"]
  ?? "/Applications/Google Chrome.app"
let automationMarkers = ["--headless", "--remote-debugging-port", "--remote-debugging-pipe"]

func isAutomation(_ argv: [String]) -> Bool {
  argv.dropFirst().contains { arg in automationMarkers.contains { arg.hasPrefix($0) } }
}

func shouldHandOff(argv: [String], onScreenWindows: Int) -> Bool {
  isAutomation(argv) && onScreenWindows == 0
}

// What the periodic self-check should do, plus the updated missed count.
// A windowless automation Chrome in front is handed off at once. A frontmost
// PID change with zero activation events, or a window-server front owner with
// no NSWorkspace frontmost app, counts as a dead event stream; two in a row
// restart the guard. A window-owner-only change is not a restart signal.
func selfCheckAction(isAutomation: Bool, frontWindows: Int,
                     previousFront: Int32, frontApp: Int32, windowOwner: Int32,
                     eventsSince: Int, missedChecks: Int) -> (action: String, missed: Int) {
  let frontMoved = previousFront > 0 && frontApp > 0 && previousFront != frontApp
  let lostConnection = windowOwner > 0 && frontApp <= 0
  if (frontMoved || lostConnection) && eventsSince == 0 {
    let missed = missedChecks + 1
    return (missed >= missedLimit ? "restart" : "ok", missed)
  }
  if frontApp > 0 && isAutomation && frontWindows == 0 {
    return ("heal", 0)
  }
  return ("ok", 0)
}

let missedLimit = 2

// The pid that owns the top normal (layer 0) on-screen window, or 0.
func frontWindowOwner() -> Int32 {
  guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    as? [[String: Any]]
  else { return 0 }
  let top = windows.first { ($0[kCGWindowLayer as String] as? Int) == 0 }
  return top?[kCGWindowOwnerPID as String] as? Int32 ?? 0
}

// Count the pid's normal (layer 0) windows that are on screen now.
func onScreenWindowCount(_ pid: pid_t) -> Int {
  guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
    as? [[String: Any]]
  else { return 0 }
  return windows.filter {
    ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
  }.count
}

// Read a process's argv with sysctl KERN_PROCARGS2 (same data as `ps -o command`).
func processArguments(_ pid: pid_t) -> [String]? {
  var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
  var size = 0
  guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
  var buffer = [UInt8](repeating: 0, count: size)
  guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
  let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
  var index = 4
  while index < size, buffer[index] != 0 { index += 1 }  // executable path
  while index < size, buffer[index] == 0 { index += 1 }  // padding
  var args: [String] = []
  while args.count < argc, index < size {
    let start = index
    while index < size, buffer[index] != 0 { index += 1 }
    args.append(String(decoding: buffer[start..<index], as: UTF8.self))
    index += 1
  }
  return args
}

func log(_ message: String) {
  let stamp = ISO8601DateFormatter().string(from: Date())
  FileHandle.standardOutput.write("\(stamp) chrome-dock-guard: \(message)\n".data(using: .utf8)!)
}

if CommandLine.arguments.count > 1, CommandLine.arguments[1] == "--classify" {
  print(isAutomation(Array(CommandLine.arguments.dropFirst(2))) ? "automation" : "user")
  exit(0)
}
if CommandLine.arguments.count > 2, CommandLine.arguments[1] == "--decide",
   let windows = Int(CommandLine.arguments[2]) {
  let argv = Array(CommandLine.arguments.dropFirst(3))
  print(shouldHandOff(argv: argv, onScreenWindows: windows) ? "hand-off" : "keep")
  exit(0)
}
if CommandLine.arguments.count == 9, CommandLine.arguments[1] == "--selfcheck",
   (CommandLine.arguments[2] == "0" || CommandLine.arguments[2] == "1") {
  let n = CommandLine.arguments.dropFirst(3).compactMap { Int($0) }
  if n.count == 6 {
    let result = selfCheckAction(isAutomation: CommandLine.arguments[2] == "1",
                                 frontWindows: n[0], previousFront: Int32(n[1]),
                                 frontApp: Int32(n[2]), windowOwner: Int32(n[3]),
                                 eventsSince: n[4], missedChecks: n[5])
    print("\(result.action) \(result.missed)")
    exit(0)
  }
}
if CommandLine.arguments.count > 1 {
  FileHandle.standardError.write("chrome-dock-guard: unknown arguments \(CommandLine.arguments.dropFirst())\n".data(using: .utf8)!)
  exit(2)
}

final class Guard {
  private var lastStart = Date.distantPast
  private var frontmostObservation: NSKeyValueObservation?
  // Self-check state, owned by this Guard (process lifetime, main queue only).
  private var lastFront: Int32 = 0
  private var eventsSinceCheck = 0
  private var missedWorkspaceChecks = 0

  func start() {
    // A headless Chrome becomes frontmost without ever posting
    // didActivateApplicationNotification, so watch frontmostApplication too.
    frontmostObservation = NSWorkspace.shared.observe(\.frontmostApplication, options: [.new]) {
      [weak self] _, change in
      guard let app = change.newValue ?? nil else { return }
      DispatchQueue.main.async { self?.handle(app) }
    }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      else { return }
      self?.handle(app)
    }
    log("watching activations of \(chromeBundleID)")
    // A windowless agent Chrome may already be in front when the guard starts.
    if let front = NSWorkspace.shared.frontmostApplication { handle(front) }
    lastFront = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.selfCheck() }
  }

  private func selfCheck() {
    // KVO hops to the main queue with DispatchQueue.main.async; yield one
    // turn so an already-queued handle() increments eventsSinceCheck first.
    DispatchQueue.main.async { [weak self] in self?.finishSelfCheck() }
  }

  private func finishSelfCheck() {
    let owner = frontWindowOwner()
    let frontApp = NSWorkspace.shared.frontmostApplication
    let frontPid = frontApp?.processIdentifier ?? 0
    var automation = false
    var windows = 0
    if let app = frontApp, app.bundleIdentifier == chromeBundleID,
       let argv = processArguments(frontPid) {
      automation = isAutomation(argv)
      windows = onScreenWindowCount(frontPid)
    }
    let (action, missed) = selfCheckAction(isAutomation: automation, frontWindows: windows,
                                           previousFront: lastFront, frontApp: frontPid,
                                           windowOwner: owner, eventsSince: eventsSinceCheck,
                                           missedChecks: missedWorkspaceChecks)
    lastFront = frontPid
    eventsSinceCheck = 0
    missedWorkspaceChecks = missed
    switch action {
    case "restart":
      log("frontmost app changed with no activation event (or NSWorkspace lost its frontmost app); exiting so launchd restarts the guard")
      exit(75)
    case "heal":
      if let app = frontApp {
        log("self-check found windowless automation Chrome pid \(frontPid) frontmost; handing off")
        handle(app)
      }
    default:
      break
    }
  }

  private let debug = ProcessInfo.processInfo.environment["DOTFILES_CHROME_DOCK_GUARD_DEBUG"] == "1"

  private func handle(_ app: NSRunningApplication) {
    eventsSinceCheck += 1
    if debug {
      log("activated \(app.bundleIdentifier ?? "nil") pid \(app.processIdentifier) argv \(processArguments(app.processIdentifier) ?? [])")
    }
    guard isAutomationChrome(app) else { return }
    raiseUserChrome(replacing: app, attempt: 1)
  }

  private func isAutomationChrome(_ app: NSRunningApplication) -> Bool {
    guard app.bundleIdentifier == chromeBundleID,
          let argv = processArguments(app.processIdentifier)
    else { return false }
    return shouldHandOff(argv: argv, onScreenWindows: onScreenWindowCount(app.processIdentifier))
  }

  private func raiseUserChrome(replacing app: NSRunningApplication, attempt: Int) {
    let userChrome = NSRunningApplication.runningApplications(withBundleIdentifier: chromeBundleID)
      .first { candidate in
        guard let args = processArguments(candidate.processIdentifier) else { return false }
        return !isAutomation(args)
      }
    if let userChrome {
      userChrome.activate(options: [.activateAllWindows])
      log("automation Chrome pid \(app.processIdentifier) frontmost; raised user Chrome pid \(userChrome.processIdentifier) (try \(attempt))")
      // The agent Chrome can grab the front again in the same click; re-check.
      guard attempt < 3 else { return }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
        guard let self, let front = NSWorkspace.shared.frontmostApplication,
              self.isAutomationChrome(front)
        else { return }
        self.raiseUserChrome(replacing: front, attempt: attempt + 1)
      }
      return
    }
    // A cold start takes a few seconds; do not stack launches meanwhile.
    guard Date().timeIntervalSince(lastStart) > 10 else { return }
    lastStart = Date()
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-n", "-a", chromeAppPath]
    do {
      try open.run()
      log("automation Chrome pid \(app.processIdentifier) frontmost; started user Chrome")
    } catch {
      log("automation Chrome pid \(app.processIdentifier) frontmost; failed to start user Chrome: \(error)")
    }
  }
}

// Workspace activation notifications need an NSApplication connection to the
// window server; a bare RunLoop never receives them. `.prohibited` keeps the
// guard out of the Dock and Cmd-Tab.
let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
let watcher = Guard()
watcher.start()
application.run()
