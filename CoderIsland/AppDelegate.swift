import AppKit
import Darwin
import SwiftUI

// MARK: - Lifecycle trace

/// Append-only record of process lifecycle events at
/// `~/Library/Logs/CoderIsland/lifecycle.log`: launch, socket activity,
/// sweep ticks, termination.
///
/// `debugLog()` writes to os_log, which `log show` routinely misses
/// (AGENTS.md §7.1 item 3). A resident service needs a file that is still
/// readable after the process is gone — that is the whole point of this one.
///
/// File-scope rather than a type member because `HookServerSocket` calls it
/// too, and the Xcode project is hand-maintained — adding a source file is
/// not free.
let lifecycleLogURL: URL = FileManager.default
    .homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/CoderIsland", isDirectory: true)
    .appendingPathComponent("lifecycle.log")

private let lifecycleTraceQueue = DispatchQueue(label: "com.coderisland.lifecycle-trace")

/// Kept open for the life of the process. Opening/closing a `FileHandle` per
/// line cost enough to throttle `acceptPending` (measured: 5.5 accepts/s under
/// a 200-connection burst, with the listener backlog overflowing), and the hook
/// helper blocks on our reply — a slow accept is a stalled agent. `O_APPEND`
/// makes each write atomic, so no seek and no handle churn.
private var lifecycleTraceFD: Int32 = -1
private var lifecycleWritesSinceRotateCheck = 0

func islandTrace(_ event: String, _ detail: String = "") {
    let stamp = AgentManager.iso8601TraceFormatter.string(from: Date())
    let line = detail.isEmpty ? "\(stamp) \(event)\n" : "\(stamp) \(event) \(detail)\n"
    guard let data = line.data(using: .utf8) else { return }
    lifecycleTraceQueue.sync {
        // Rotate by size; a stat every 256 lines is cheap and keeps a
        // long-running menu-bar app from filling the disk (52.7 MB observed).
        if lifecycleTraceFD >= 0 {
            lifecycleWritesSinceRotateCheck += 1
            if lifecycleWritesSinceRotateCheck >= 256 {
                lifecycleWritesSinceRotateCheck = 0
                if let attrs = try? FileManager.default.attributesOfItem(atPath: lifecycleLogURL.path),
                   let size = attrs[.size] as? NSNumber,
                   size.intValue > 5_000_000 {
                    _ = close(lifecycleTraceFD)
                    lifecycleTraceFD = -1
                    let rotated = lifecycleLogURL.appendingPathExtension("1")
                    try? FileManager.default.removeItem(at: rotated)
                    try? FileManager.default.moveItem(at: lifecycleLogURL, to: rotated)
                }
            }
        }
        if lifecycleTraceFD < 0 {
            _ = try? FileManager.default.createDirectory(
                at: lifecycleLogURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            lifecycleTraceFD = open(lifecycleLogURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        }
        guard lifecycleTraceFD >= 0 else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            _ = write(lifecycleTraceFD, base, raw.count)
        }
    }
}

// MARK: - SIGPIPE guard

/// Pre-opened descriptor the handler writes to. A signal handler cannot
/// allocate or take a lock, so everything it needs is prepared at install time.
private var sigpipeTraceFD: Int32 = -1
private var sigpipeFrames: UnsafeMutablePointer<UnsafeMutableRawPointer?>?

/// First SIGPIPE is captured with a backtrace and then disarmed.
///
/// The writer could not be identified statically: every accepted socket
/// already carries `SO_NOSIGPIPE` and the app has no other socket or pipe
/// writes, yet launchd recorded three deaths as `exited due to SIGPIPE |
/// sent by Coder Island[pid]`. So let the kernel name the caller. After the
/// handler returns, the disposition is SIG_IGN and the interrupted write
/// fails with EPIPE instead of terminating the process.
private func handleSIGPIPE(_ signalNumber: Int32) {
    let note: StaticString = "SIGPIPE caught — backtrace below, switching to SIG_IGN\n"
    note.withUTF8Buffer { buffer in
        guard sigpipeTraceFD >= 0 else { return }
        _ = write(sigpipeTraceFD, buffer.baseAddress, buffer.count)
    }
    if let frames = sigpipeFrames, sigpipeTraceFD >= 0 {
        let depth = backtrace(frames, 32)
        backtrace_symbols_fd(frames, depth, sigpipeTraceFD)
    }
    signal(SIGPIPE, SIG_IGN)
}

// MARK: - Crash evidence

/// Pre-opened descriptor and per-process header for the fatal-signal handler.
/// A signal handler may not allocate, take a lock, or format a date, so both
/// are prepared at install time. macOS still writes its own `.ips` report; this
/// file exists so a crash on a background thread also leaves a readable stack
/// in the app's log directory.
private var crashTraceFD: Int32 = -1
private var crashTraceFrames: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
private var crashTraceHeader: [UInt8] = []

private func crashLogURL() -> URL {
    lifecycleLogURL.deletingLastPathComponent().appendingPathComponent("crash.log")
}

/// Appends `text` to `url`, rotating to `<name>.1` once the file exceeds
/// `maxBytes`. The lifecycle/hook/payload logs grew unbounded before
/// (lifecycle.log hit 52.7 MB by 2026-12-04).
func appendToLog(_ text: String, at url: URL, maxBytes: Int = 5_000_000) {
    let fm = FileManager.default
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let attrs = try? fm.attributesOfItem(atPath: url.path),
       let size = attrs[.size] as? NSNumber,
       size.intValue > maxBytes {
        let rotated = url.appendingPathExtension("1")
        try? fm.removeItem(at: rotated)
        try? fm.moveItem(at: url, to: rotated)
    }
    if !fm.fileExists(atPath: url.path) {
        fm.createFile(atPath: url.path, contents: nil)
    }
    guard let data = text.data(using: .utf8),
          let handle = try? FileHandle(forWritingTo: url) else { return }
    defer { try? handle.close() }
    do {
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    } catch {}
}

private func handleUncaughtException(_ exception: NSException) {
    let text = "uncaught-exception \(exception.name.rawValue): \(exception.reason ?? "-")\n"
        + exception.callStackSymbols.joined(separator: "\n") + "\n"
    appendToLog(text, at: crashLogURL())
}

/// Writes the current thread's backtrace, then restores the default
/// disposition and re-raises so macOS still emits its `.ips` report.
private func handleFatalSignal(_ signalNumber: Int32) {
    if crashTraceFD >= 0 {
        crashTraceHeader.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = write(crashTraceFD, base, raw.count)
            }
        }
        if let frames = crashTraceFrames {
            let depth = backtrace(frames, 32)
            backtrace_symbols_fd(frames, depth, crashTraceFD)
        }
        _ = fsync(crashTraceFD)
    }
    signal(signalNumber, SIG_DFL)
    raise(signalNumber)
}

private func installCrashGuards() {
    let url = crashLogURL()
    try? FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    // Bound the evidence file; keep one previous generation.
    if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
       let size = attrs[.size] as? NSNumber,
       size.intValue > 1_000_000 {
        let rotated = url.appendingPathExtension("1")
        try? FileManager.default.removeItem(at: rotated)
        try? FileManager.default.moveItem(at: url, to: rotated)
    }
    crashTraceHeader = Array("crash pid=\(getpid())\n".utf8)
    crashTraceFD = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    crashTraceFrames = .allocate(capacity: 32)
    NSSetUncaughtExceptionHandler(handleUncaughtException)
    for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
        _ = signal(sig, handleFatalSignal)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    private var islandWindow: NotchWindow?
    private let agentManager = AgentManager()
    private var settingsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installProcessGuards()

        // Register default values for any UserDefaults key that
        // non-View code reads — `@AppStorage("foo") = true` only
        // affects the SwiftUI binding's initial value, not the
        // underlying UserDefaults, so without this our suppression /
        // settings code reads false until the user first toggles.
        var defaults: [String: Any] = [
            "smartSuppression": true,
            "showUsageLimits": true,
            HookServer.pendingRequestTTLDefaultsKey: HookServer.defaultPendingRequestTTL,
        ]
        for (key, value) in AgentCapabilitySettings.defaultRegistrations {
            defaults[key] = value
        }
        UserDefaults.standard.register(defaults: defaults)

        // Optional test hooks: run parser regression tests and log to
        // ~/Library/Logs/CoderIsland/parser-tests.log or
        // ~/Library/Logs/CoderIsland/codex-parser-tests.log. Triggered by
        // launching with env vars or command-line args.
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments
        if env["CODER_ISLAND_RUN_PARSER_TESTS"] == "1" || args.contains("--run-parser-tests") {
            let summary = ParserTests.runAll()
            debugLog("[ParserTests] \(summary)")
        }
        if env["CODER_ISLAND_RUN_CODEX_PARSER_TESTS"] == "1" || args.contains("--run-codex-parser-tests") {
            let summary = CodexParserTests.runAll()
            debugLog("[CodexParserTests] \(summary)")
        }
        if env["CODER_ISLAND_DEBUG_USAGE_PROBE"] == "1" || args.contains("--debug-usage-probe") {
            // Fire-and-log: dumps `claude /usage` and `codex /status` raw
            // PTY output to ~/Library/Logs/CoderIsland/usage-probe-debug.log
            // so we can hand-write the parser against the actual format.
            Task.detached(priority: .background) {
                await UsageProbeDebug.runOnce()
            }
        }

        // Sync the cached "Launch at login" pref from the system source
        // of truth — the user may have toggled it off in System Settings
        // → General → Login Items between runs.
        UserDefaults.standard.set(LoginItemHelper.currentlyEnabled(),
                                  forKey: "launchAtLogin")

        registerIslandActions()
        agentManager.startMonitoring()
        showIsland()
        startHookServer()
        UsageManager.shared.start()

        SoundManager.shared.playAppStarted()
    }

    /// Runs before anything else in the launch path.
    ///
    /// Two things must be true for a resident notification server: a write to
    /// a peer that already hung up must not kill the process, and the system
    /// must not reap it for having no windows. The SIGPIPE guard is armed here
    /// and disarmed by the handler itself after one capture, so exactly one
    /// backtrace is recorded and every later write fails softly with EPIPE.
    private func installProcessGuards() {
        let dir = lifecycleLogURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        sigpipeTraceFD = open(lifecycleLogURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        sigpipeFrames = .allocate(capacity: 32)
        _ = signal(SIGPIPE, handleSIGPIPE)

        installCrashGuards()

        // Returns Void, so the trace line is the only record that it ran.
        ProcessInfo.processInfo.disableAutomaticTermination("notch notification server")

        let executable = Bundle.main.executablePath ?? "unknown"
        let attributes = try? FileManager.default.attributesOfItem(atPath: executable)
        let exeStamp = (attributes?[.modificationDate] as? Date)
            .map { AgentManager.iso8601TraceFormatter.string(from: $0) } ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        islandTrace(
            "launch",
            "pid=\(getpid()) ppid=\(getppid()) build=\(build) exe-mtime=\(exeStamp) trace-fd=\(sigpipeTraceFD)"
        )
        islandTrace("automatic-termination-disabled", "reason=notch notification server")
    }

    func applicationWillTerminate(_ notification: Notification) {
        islandTrace("will-terminate", "pid=\(getpid())")
    }

    private func showIsland() {
        let window = NotchWindow(agentManager: agentManager)
        window.show()
        islandWindow = window

        // Auto-expand when Claude asks a question
        agentManager.onAskAppeared = { [weak self] in
            SoundManager.shared.playAskQuestion()
            guard let vm = self?.islandWindow?.viewModel, !vm.isExpanded else { return }
            vm.toggle()
        }
    }

    private func registerIslandActions() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(openSettings),
            name: .coderIslandOpenSettings,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(quitApp),
            name: .coderIslandQuitApp,
            object: nil
        )
    }

    private func startHookServer() {
        let server = HookServer.shared
        server.start()

        server.onPermissionRequest = { [weak self] request in
            self?.islandWindow?.viewModel.addPermission(request)
        }

        server.onAskQuestion = { [weak self] request in
            self?.islandWindow?.viewModel.addAsk(request)
        }

        // Hook events carry the conversation id, which stops matching the
        // session row after the user runs /clear. The manager resolves it by
        // pid in that case (see AgentManager.canonicalSessionId).
        server.canonicalSessionId = { [weak self] hookId, hookPid in
            self?.agentManager.canonicalSessionId(hookId: hookId, hookPid: hookPid) ?? hookId
        }

        // The sweeper drops stale requests on its own; take the banner
        // down too, otherwise it stays clickable while every button is
        // already a no-op.
        server.onRequestExpired = { [weak self] requestId in
            self?.islandWindow?.viewModel.expirePendingRequest(id: requestId)
        }

        server.onCodeArtsSession = { [weak self] sessionId, pid, cwd in
            self?.agentManager.registerCodeArtsSession(sessionId: sessionId, pid: pid, cwd: cwd)
        }

        // Every ZCode hook payload doubles as a session heartbeat; see
        // AgentManager.registerZcodeSession.
        server.onZcodeSession = { [weak self] sessionId, pid, cwd, eventName in
            self?.agentManager.registerZcodeSession(
                sessionId: sessionId, pid: pid, cwd: cwd, eventName: eventName
            )
        }

        server.onLifecycleEvent = { [weak self] eventName, sessionId, agentId, toolName, toolInput, errorMessage in
            self?.agentManager.applyHookEvent(
                eventName: eventName,
                sessionId: sessionId,
                agentId: agentId,
                toolName: toolName,
                toolInput: toolInput,
                errorMessage: errorMessage
            )
        }

        // Qoder's events are the only proof its GUI sessions exist (ADR 0016),
        // so they feed a dedicated registry instead of applyHookEvent, which
        // expects a row the scan has already discovered.
        server.onQoderLifecycleEvent = { [weak self] eventName, sessionId, cwd, toolName, toolInput, errorMessage in
            self?.agentManager.applyQoderHookEvent(
                eventName: eventName,
                sessionId: sessionId,
                cwd: cwd,
                toolName: toolName,
                toolInput: toolInput,
                errorMessage: errorMessage
            )
        }

        // Keep hook scripts & settings.json in sync with the current app version.
        // If the user has the toggle on, re-run install() so any script/matcher
        // changes from an app update take effect without manual toggling.
        if UserDefaults.standard.bool(forKey: "askHooksEnabled") {
            HookInstaller.shared.install()
        }
    }

    @objc private func openSettings() {
        islandWindow?.viewModel.collapse()

        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        // Standard macOS settings window: titled + closable + miniaturizable
        // + resizable so users get the full traffic-light triplet and can
        // resize the sidebar layout. Title bar is shown (no longer
        // transparent) because the NavigationSplitView sidebar already
        // owns the leading edge — overlapping a translucent title bar
        // looked muddy.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Coder Island Settings"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor.black
        window.contentView = NSHostingView(rootView: SettingsView())
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
    }

    @objc private func quitApp() {
        islandWindow?.viewModel.collapse()

        let alert = NSAlert()
        alert.messageText = "Quit Coder Island?"
        alert.informativeText = "This will close Coder Island and stop monitoring sessions."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSApp.terminate(nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}

extension Notification.Name {
    static let coderIslandOpenSettings = Notification.Name("coderIslandOpenSettings")
    static let coderIslandQuitApp = Notification.Name("coderIslandQuitApp")
    static let coderIslandReevaluateFullscreen = Notification.Name("coderIslandReevaluateFullscreen")
    static let coderIslandReevaluateDisplay = Notification.Name("coderIslandReevaluateDisplay")
}
