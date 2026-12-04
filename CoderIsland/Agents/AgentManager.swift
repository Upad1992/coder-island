import Foundation
import Combine
import AppKit
import os

private let log = Logger(subsystem: "com.coderisland.app", category: "AgentManager")

func debugLog(_ msg: String) {
    log.debug("\(msg)")
}

class AgentManager: ObservableObject {
    @Published var sessions: [AgentSession] = []
    var onAskAppeared: (() -> Void)?
    private var scanTimer: Timer?
    private var currentScanInterval: TimeInterval = 3.0
    private var knownSessionIds: Set<String> = []

    /// Every scan runs on this serial queue. Scan bodies keep mutable caches
    /// (WorkBuddy/DuMate database URLs, stamps and last results) that they
    /// mutate without locks; two overlapping scans could release a cached
    /// `URL` while the other thread was reading it. That over-release killed
    /// the app in `duMateDatabaseURL()` / `scanDuMateSessions()` (crash
    /// reports 2026-12-02 and 2026-12-04).
    private let scanQueue = DispatchQueue(label: "com.coderisland.agentScan", qos: .utility)
    /// Coalesces scan requests. The timer and five hook paths all ask for
    /// scans; without this gate a scan slower than the interval would let
    /// requests pile up behind it.
    private let scanGate = NSLock()
    private var scanScheduled = false

    /// Conversation id → the agent process that reported it through a hook,
    /// and when. The only trustworthy answer to "which conversation is this
    /// process in" — the session file keeps the id from process start and
    /// `/clear` never rewrites it. Persisted because the scan needs it after a
    /// restart, before any hook has arrived.
    private var conversationOwners: [String: ConversationOwner] =
        AgentManager.loadConversationOwners()
    /// Guards `conversationOwners`: hook ingestion writes it on the main
    /// queue, the scan reads it on its background queue. Unsynced access to a
    /// refcounted dictionary is the same ARC race class that killed the DuMate
    /// scan (crash reports 2026-12-02/04).
    private let conversationOwnersLock = NSLock()
    private let monitorStartedAt = Date()
    private let claudeDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    private let codexDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    private let codebuddyDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codebuddy")
    private let traceLogURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/CoderIsland", isDirectory: true)
        .appendingPathComponent("status-trace.log")

    /// Parses Claude Code transcript timestamps like "2026-04-07T07:27:12.576Z".
    static let iso8601Formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Formats trace-log timestamps (no fractional seconds, e.g.
    /// "2026-04-08T14:30:45Z"). Cached because `ISO8601DateFormatter()`
    /// is surprisingly expensive to construct (initializes ICU locale
    /// data) and the trace path runs every 1-3 seconds per session.
    static let iso8601TraceFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let codexDesktopStartupVisibilityGrace: TimeInterval = 8
    private static let codexDesktopRecentThreadWindow: TimeInterval = 20

    /// Sessions announced by the CodeArts plugin. CodeArts keeps its sessions in
    /// a SQLite database the agent itself writes, so there is no per-session file
    /// for the scanners to poll — the plugin, which runs inside the agent
    /// process, is the only source that knows a session exists.
    /// Keyed by session id; entries go away when the plugin stops reporting,
    /// which is exactly when CodeArts exits.
    private var codeArtsSessions: [String: CodeArtsSessionReport] = [:]
    /// Guards `codeArtsSessions`. It is written from the socket callback on the
    /// main queue and read (and pruned) from the scan's background queue, so
    /// touching the dictionary from both without a lock is a data race.
    private let codeArtsRegistryQueue = DispatchQueue(label: "com.coderisland.codeArtsRegistry")
    /// Generous on purpose. The plugin's heartbeat shares the agent's event
    /// loop, so a heavy TUI render can delay it by minutes — measured at 170s
    /// between two beats. Expiry is only a backstop: whether CodeArts is still
    /// alive is decided by the pid check in `scanCodeArtsSessions`, which
    /// catches a quit within one scan interval.
    private static let codeArtsReportTTL: TimeInterval = 300

    private struct CodeArtsSessionReport {
        let pid: Int32
        let cwd: String?
        let reportedAt: Date
    }

    // MARK: - ZCode registry (GUI, hook-fed — ADR 0015)

    /// ZCode sessions, like CodeArts', have no file or database this app can
    /// poll — every hook payload is the only proof the session exists, so each
    /// one doubles as a heartbeat. Keyed by session id.
    private var zcodeSessions: [String: ZcodeSessionReport] = [:]
    /// Guards `zcodeSessions`: written from the socket callback on the main
    /// queue, read (and pruned) from the scan's background queue.
    private let zcodeRegistryQueue = DispatchQueue(label: "com.coderisland.zcodeRegistry")
    /// Generous because ZCode events are sparse by nature: a GUI session the
    /// user is thinking over fires nothing for long stretches. The 30-minute
    /// activity window mirrors Trae's (ADR 0004); a finished session drops
    /// after ten minutes like every polled GUI platform.
    private static let zcodeReportTTL: TimeInterval = 1800
    private static let zcodeFinishedStaleAfter: TimeInterval = 600

    private struct ZcodeSessionReport {
        let pid: Int32
        let cwd: String?
        var lastEventAt: Date
        /// Set when the session's `Stop` event arrived; drives the ten-minute
        /// linger of a finished row. nil while the session is live.
        var finishedAt: Date?
    }

    func startMonitoring() {
        scanForSessions()
        rescheduleScanTimer(interval: 3.0)
        #if DEBUG
        startScanStressIfRequested()
        #endif
    }

    #if DEBUG
    /// Thread-Sanitizer reproducer for the scan-cache race that killed the app
    /// on 2026-12-02 and 2026-12-04 (over-released `URL` in
    /// `duMateDatabaseURL()`). With `CODER_ISLAND_STRESS_SCAN=1`, many scan
    /// requests are fired from concurrent threads so overlapping scans are
    /// guaranteed instead of waiting hours for a natural overlap. Debug-only.
    private func startScanStressIfRequested() {
        guard ProcessInfo.processInfo.environment["CODER_ISLAND_STRESS_SCAN"] == "1" else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            for _ in 0..<25 {
                for _ in 0..<8 {
                    self?.scanForSessions()
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }
    #endif

    func stopMonitoring() {
        scanTimer?.invalidate()
        scanTimer = nil
    }

    // MARK: - Hook event intake
    //
    // Entry point for Claude Code hook events (PreToolUse / PostToolUse /
    // PostToolUseFailure / Stop / StopFailure / UserPromptSubmit). These
    // give us real-time status updates that would otherwise be delayed by
    // the jsonl polling scan. Called on the main queue from HookServer.
    //
    // Subagent events (with a non-empty `agentId`) are currently ignored
    // here — main-agent-only updates keep the existing session model clean.
    // MARK: - Session identity
    //
    // A hook reports the id of the *conversation*, and normally that is the id
    // this app keys the session by. The two diverge when a CLI starts a new
    // conversation in the same process — Claude Code does this on `/clear` and
    // keeps the old id in its session file, so every event then arrives with an
    // id no session row is keyed by and the card renders as an orphan. The pid
    // survives that boundary, which is why the launcher reports `$PPID`
    // (see HookInstaller). Measured on Claude Code; the fallback is left
    // platform-agnostic because an unchanged id never reaches it.

    /// Pure matcher, unit-tested in ParserTests.
    ///
    /// - Exact id match wins: that is the normal path and lets a genuinely new
    ///   session stay separate even if it happens to share a pid.
    /// - Otherwise fall back to the pid of the process that reported the event.
    /// - Otherwise return the id untouched, so the caller still produces the
    ///   orphan card it always did instead of attaching to the wrong session.
    static func resolveSessionIdentity(
        hookId: String,
        hookPid: Int32?,
        liveIds: Set<String>,
        sessionIdByPid: [Int32: String]
    ) -> String {
        if liveIds.contains(hookId) { return hookId }
        if let pid = hookPid, let canonical = sessionIdByPid[pid] { return canonical }
        return hookId
    }

    /// Main-queue entry point for `HookServer`.
    ///
    /// Applies to every agent type on purpose: whether a CLI rewrites its
    /// session file after `/clear` is the CLI's business, and we have only
    /// measured it for Claude Code. pid matching is inert when the reported id
    /// already matches a row, so platforms that never diverge pay nothing.
    func canonicalSessionId(hookId: String, hookPid: Int32?) -> String {
        let resolve = { [weak self] () -> String in
            guard let self = self else { return hookId }
            // Remember which process this conversation belongs to. Hook ids are
            // the only place the mapping exists — the session file keeps the id
            // from process start and is never updated after `/clear`.
            if let pid = hookPid, pid > 0 {
                self.recordConversationOwner(conversationId: hookId, pid: pid)
            }
            // Two rows can briefly share a pid (a row keeps the old pid until
            // the next scan merges it, and embedded sessions have their own
            // row). Picking either one would attach the card to the wrong
            // session, which is worse than leaving it as an orphan, so an
            // ambiguous pid simply does not participate.
            var idsByPid: [Int32: Set<String>] = [:]
            for session in self.sessions where session.pid > 0 {
                idsByPid[session.pid, default: []].insert(session.id)
            }
            var byPid: [Int32: String] = [:]
            for (pid, ids) in idsByPid where ids.count == 1 {
                byPid[pid] = ids.first
            }
            let resolved = AgentManager.resolveSessionIdentity(
                hookId: hookId,
                hookPid: hookPid,
                liveIds: Set(self.sessions.map { $0.id }),
                sessionIdByPid: byPid
            )
            if resolved != hookId {
                debugLog("[Session] hook id \(hookId.prefix(8)) -> session \(resolved.prefix(8)) via pid \(hookPid ?? 0)")
            }
            return resolved
        }
        if Thread.isMainThread { return resolve() }
        return DispatchQueue.main.sync(execute: resolve)
    }

    func applyHookEvent(
        eventName: String,
        sessionId: String,
        agentId: String?,
        toolName: String?,
        toolInput: [String: Any]?,
        errorMessage: String?
    ) {
        if agentId != nil && !(agentId ?? "").isEmpty {
            // Subagent event — not tracked yet.
            return
        }
        guard let idx = sessions.firstIndex(where: { $0.id == sessionId }) else {
            // The session hasn't been discovered by the scan yet. Schedule
            // one more scan pass so it shows up on the next tick.
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.scanForSessions()
            }
            return
        }
        let session = sessions[idx]
        let oldStatus = session.status
        var reason = "hook=\(eventName)"

        switch eventName {
        case "SessionStart":
            // Codex-only event (Claude Code doesn't fire it on our side).
            // Session was already discovered — the guard above schedules a
            // scan if not. Nothing to mutate here; keep the session as-is
            // and let the periodic scan fill in jsonl-derived state.
            break
        case "PreToolUse":
            if let toolName = toolName {
                session.subtitle = describeToolUsage(tool: toolName, input: toolInput)
                session.status = .running
                reason += " tool=\(toolName)"
            }
        case "PostToolUse":
            // Tool finished successfully — stay in running, let the next
            // PreToolUse or Stop update the subtitle. Keep the prior subtitle
            // so the UI doesn't flicker to "Thinking..." for sub-millisecond
            // gaps between tools.
            session.status = .running
        case "PostToolUseFailure":
            if let toolName = toolName {
                session.subtitle = "Error: \(toolName)"
                reason += " tool=\(toolName)"
            } else {
                session.subtitle = "Tool error"
            }
            session.status = .running
        case "UserPromptSubmit":
            session.subtitle = "Thinking..."
            session.status = .running
            // A new user prompt resets the completion-acknowledged marker so
            // the next Stop event can trigger the completion sound again.
            session.acknowledgedCompletionMarker = nil
            session.completionMarker = nil  // Clear hook-stop marker for new turn
            // Mark the submit timestamp so the next ~3s of scans don't
            // mistakenly play a completion sound: the jsonl tail may still
            // show the previous turn's end_turn because the new user prompt
            // hasn't been flushed yet, and we'd otherwise transition
            // .running → .justFinished for stale data.
            session.lastUserPromptSubmitAt = Date()
        case "session.status":
            // CodeArts kernel busy signal relayed by the plugin (event-ca,
            // hook_event_name session.status, tool_input {status:"busy"}).
            // Flips the row back to running on every work resumption without
            // touching the subtitle — the last tool name stays visible until
            // Stop/idle. Measured 2026-11-20: without it the row sat at
            // .idle ("Ready") for the whole task, because the white-card
            // flood that used to drive it by accident is gone
            // (docs/codearts-card-volume.md).
            if (toolInput?["status"] as? String) == "busy" {
                session.status = .running
            }
        case "Stop", "session.idle":
            // Authoritative main-agent completion. Overrides the jsonl
            // end_turn fallback which has historically misfired on
            // sidechain subagent turns.
            // `session.idle` is CodeArts' bus event for the same thing; the
            // only lifecycle event its plugin relays today.
            session.status = .justFinished
            let marker = "hook-stop:\(sessionId):\(Date().timeIntervalSince1970)"
            session.completionMarker = marker
            // Play the completion sound — but only if we weren't already
            // in a just-finished state (avoid double-firing from races).
            if oldStatus.isActive {
                SoundManager.shared.playTaskComplete()
            }
        case "StopFailure":
            session.status = .error
            if let msg = errorMessage, !msg.isEmpty {
                session.subtitle = "Stop failed: \(msg)"
            } else {
                session.subtitle = "Stop failed"
            }
        default:
            return
        }

        session.lastUpdated = Date()
        traceStatusTransition(
            event: "hook_event",
            session: session,
            oldStatus: oldStatus,
            reason: reason
        )
    }

    func acknowledgeRecentCompletion(sessionId: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == sessionId }) else { return }

        let session = sessions[idx]
        let marker = stableCompletionMarker(for: session)
        let oldStatus = session.status

        session.completionMarker = marker
        session.acknowledgedCompletionMarker = marker
        session.status = .idle
        session.lastUpdated = Date()

        let ts = AgentManager.iso8601TraceFormatter.string(from: Date())
        let safeTask = session.taskName.replacingOccurrences(of: "\n", with: "\\n")
        let safeMarker = (marker ?? "-").replacingOccurrences(of: "\n", with: "\\n")
        traceLine("\(ts) [completion_acknowledged] agent=\(session.agentType.rawValue) id=\(session.id) task=\(safeTask) old=\(oldStatus.rawValue) new=idle marker=\(safeMarker)")
    }

    private func scanForSessions() {
        scanGate.lock()
        if scanScheduled {
            scanGate.unlock()
            return
        }
        scanScheduled = true
        scanGate.unlock()

        scanQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.scanGate.lock()
                self.scanScheduled = false
                self.scanGate.unlock()
            }

            var activeSessions: [AgentSession] = []
            var activeIds: Set<String> = []

            let claudeSessions = self.scanClaudeCodeSessions()
            activeSessions.append(contentsOf: claudeSessions)
            activeIds.formUnion(claudeSessions.map { $0.id })

            let codexSessions = self.scanCodexSessions()
            activeSessions.append(contentsOf: codexSessions)
            activeIds.formUnion(codexSessions.map { $0.id })

            let codeBuddySessions = self.scanCodeBuddySessions()
            activeSessions.append(contentsOf: codeBuddySessions)
            activeIds.formUnion(codeBuddySessions.map { $0.id })

            let traeSessions = self.scanTraeSessions()
            activeSessions.append(contentsOf: traeSessions)
            activeIds.formUnion(traeSessions.map { $0.id })

            let workBuddySessions = self.scanWorkBuddySessions()
            activeSessions.append(contentsOf: workBuddySessions)
            activeIds.formUnion(workBuddySessions.map { $0.id })

            let duMateSessions = self.scanDuMateSessions()
            activeSessions.append(contentsOf: duMateSessions)
            activeIds.formUnion(duMateSessions.map { $0.id })

            // No filesystem source: rows come from the in-agent plugin's
            // heartbeat, see `registerCodeArtsSession`.
            let codeArtsSessions = self.scanCodeArtsSessions()
            activeSessions.append(contentsOf: codeArtsSessions)
            activeIds.formUnion(codeArtsSessions.map { $0.id })

            // No filesystem source either: rows come from ZCode's own hook
            // stream, one heartbeat per payload, see `registerZcodeSession`.
            let zcodeRows = self.scanZcodeSessions()
            activeSessions.append(contentsOf: zcodeRows)
            activeIds.formUnion(zcodeRows.map { $0.id })

            // No filesystem or process source either: the GUI writes no
            // transcript and there is one app process for many chats. Rows
            // come from the hook-event registry, see `applyQoderHookEvent`.
            let qoderSessions = self.scanQoderSessions()
            activeSessions.append(contentsOf: qoderSessions)
            activeIds.formUnion(qoderSessions.map { $0.id })

            DispatchQueue.main.async {
                for session in activeSessions {
                    session.completionMarker = self.stableCompletionMarker(for: session)
                    if !self.knownSessionIds.contains(session.id) {
                        // First time seeing this session (includes app
                        // restart). If the parser says it's already
                        // finished, treat it as idle — the user either
                        // acknowledged it in a previous app run (state
                        // lost on restart) or it completed while the app
                        // was not running. Re-surfacing old completions
                        // as "just finished" is noisy.
                        if session.status.isRecentlyFinished {
                            session.status = .idle
                            session.acknowledgedCompletionMarker = session.completionMarker
                        }
                        self.sessions.append(session)
                        self.knownSessionIds.insert(session.id)
                        islandTrace(
                            "row-add",
                            "agent=\(session.agentType.rawValue) id=\(session.id) pid=\(session.pid)"
                        )
                        self.traceStatusTransition(
                            event: "session_appeared",
                            session: session,
                            oldStatus: nil,
                            reason: "initial scan insert"
                        )
                    } else if let idx = self.sessions.firstIndex(where: { $0.id == session.id }) {
                        let hadAsk = self.sessions[idx].askQuestion != nil
                        let oldStatus = self.sessions[idx].status
                        let oldSubtitle = self.sessions[idx].subtitle
                        let incomingCompletionMarker = self.stableCompletionMarker(for: session)
                        self.promoteAcknowledgedHookCompletionIfNeeded(
                            existing: self.sessions[idx],
                            incoming: session,
                            incomingCompletionMarker: incomingCompletionMarker
                        )
                        // Don't overwrite a hook-derived marker — it's
                        // authoritative and used to prevent double sounds.
                        if !(self.sessions[idx].completionMarker?.hasPrefix("hook-stop:") == true) {
                            self.sessions[idx].completionMarker = incomingCompletionMarker
                        }

                        // Grace window after a UserPromptSubmit hook. The jsonl
                        // write of the new user prompt can lag the hook by up
                        // to a few seconds, so the scan would still see
                        // end_turn as the latest decisive entry and want to
                        // flip us back to .justFinished — playing a spurious
                        // completion sound at the *start* of a new turn.
                        let userPromptGrace: TimeInterval = 5
                        let inUserPromptGrace: Bool = {
                            guard let t = self.sessions[idx].lastUserPromptSubmitAt else { return false }
                            return Date().timeIntervalSince(t) < userPromptGrace
                        }()

                        let effectiveStatus: AgentStatus = {
                            // CodeBuddy, CodeArts and ZCode have no
                            // transcript parser, so the scan knows nothing
                            // beyond "the source still reports this session".
                            // Their placeholder `.idle` must never overwrite
                            // a status a hook just derived — for these
                            // platforms the hook/plugin is the only source of
                            // truth for status.
                            if session.agentType == .codebuddy || session.agentType == .codeArts
                                || session.agentType == .zcode {
                                return self.sessions[idx].status
                            }
                            // Trae has no hooks at all, so the snapshot watcher
                            // is the only source of truth and must be allowed
                            // to move the status in both directions (a new turn
                            // genuinely does .justFinished → .running). The one
                            // thing it must not do is resurrect a card the user
                            // already acknowledged.
                            // WorkBuddy is in the same position: its database is
                            // the only source, a hook never contradicts it.
                            // DuMate likewise: the opencode database is the only
                            // place its question and turn state exist.
                            // Qoder joins them: the hook-event registry is the
                            // only place its GUI state exists, and a resumed
                            // chat legitimately walks .justFinished → .running.
                            if session.agentType == .trae || session.agentType == .workBuddy
                                || session.agentType == .duMate || session.agentType == .qoder {
                                if session.status.isRecentlyFinished,
                                   incomingCompletionMarker != nil,
                                   self.sessions[idx].acknowledgedCompletionMarker == incomingCompletionMarker {
                                    return .idle
                                }
                                return session.status
                            }
                            if session.status.isRecentlyFinished,
                               incomingCompletionMarker != nil,
                               self.sessions[idx].acknowledgedCompletionMarker == incomingCompletionMarker {
                                return .idle
                            }
                            // Idle-stickiness: once the user has acknowledged
                            // the finished card (tap → `acknowledgeRecentCompletion`),
                            // the session is `.idle` with acknowledgedCompletionMarker
                            // set. Don't let a subsequent scan un-idle it to
                            // `.running` just because the JSONL parser returned
                            // its "fallback running with no decisive recent entry"
                            // for the same turn we already dismissed. The only
                            // legitimate un-idle path is a real new turn —
                            // UserPromptSubmit → applyHookEvent → .running —
                            // which bypasses the scan's effectiveStatus entirely.
                            // `.waiting` IS still allowed through so we don't
                            // swallow a genuine ask prompt.
                            if self.sessions[idx].status == .idle
                                && self.sessions[idx].acknowledgedCompletionMarker != nil
                                && session.status == .running {
                                return .idle
                            }
                            // Stickiness: once the Stop hook (or the prior jsonl
                            // end_turn detection) marks us .justFinished, don't
                            // let a subsequent scan regress us to .running just
                            // because the jsonl end_turn hasn't been flushed to
                            // disk yet. Only UserPromptSubmit (a real new turn)
                            // — handled in applyHookEvent — can bring us back
                            // to .running. This prevents a double completion
                            // sound when the Stop hook fires between the final
                            // tool_result and the end_turn disk flush.
                            if self.sessions[idx].status == .justFinished
                                && session.status == .running {
                                return .justFinished
                            }
                            // Symmetric guard: inside the UserPromptSubmit
                            // grace window, don't let the scan flip us back
                            // from .running to .justFinished based on a stale
                            // end_turn entry.
                            if inUserPromptGrace
                                && self.sessions[idx].status == .running
                                && session.status == .justFinished {
                                return .running
                            }
                            return session.status
                        }()
                        // Only assign @Published properties when the value
                        // actually changed. AgentSession is an ObservableObject,
                        // so every write — even with the same value — fires
                        // objectWillChange and causes SwiftUI to re-render the
                        // SessionCard. Ask cards are expensive to re-render
                        // (multiple option rows), making hover visibly laggy
                        // during the JSONL polling interval.
                        let s = self.sessions[idx]
                        if s.status != effectiveStatus { s.status = effectiveStatus }
                        if s.taskName != session.taskName { s.taskName = session.taskName }
                        if session.agentType != .codebuddy && session.agentType != .codeArts
                            && session.agentType != .zcode,
                           s.subtitle != session.subtitle {
                            s.subtitle = session.subtitle
                        }
                        if s.terminalApp != session.terminalApp { s.terminalApp = session.terminalApp }
                        // Same conversation, new process (resume, /clear,
                        // restart) — keep the pid in sync or every tty lookup
                        // afterwards points at a dead or recycled process.
                        s.refreshPID(session.pid)
                        // Clear ask when no longer waiting (e.g. interrupted)
                        let newAskQ: String? = session.status == .waiting ? session.askQuestion : nil
                        let newAskO: [(label: String, description: String)]? = session.status == .waiting ? session.askOptions : nil
                        if s.askQuestion != newAskQ { s.askQuestion = newAskQ }
                        // askOptions has no Equatable; compare via label lists.
                        let oldLabels = s.askOptions?.map(\.label)
                        let newLabels = newAskO?.map(\.label)
                        if oldLabels != newLabels { s.askOptions = newAskO }
                        if s.lastUserMessage != session.lastUserMessage { s.lastUserMessage = session.lastUserMessage }
                        if s.lastAssistantMessage != session.lastAssistantMessage { s.lastAssistantMessage = session.lastAssistantMessage }
                        if session.usageInfo != nil && s.usageInfo != session.usageInfo {
                            s.usageInfo = session.usageInfo
                        }

                        // Bump lastUpdated when state actually changes
                        if effectiveStatus != oldStatus || session.subtitle != oldSubtitle {
                            self.sessions[idx].lastUpdated = Date()
                            self.traceStatusTransition(
                                event: "status_changed",
                                session: self.sessions[idx],
                                oldStatus: oldStatus,
                                reason: session.subtitle ?? "subtitle=nil"
                            )
                        }

                        // Play completion sound only when transitioning from active -> completed,
                        // and only if the Stop hook didn't already play it (hook-derived
                        // markers start with "hook-stop:").
                        let hookAlreadyPlayed = s.completionMarker?.hasPrefix("hook-stop:") == true
                        if effectiveStatus.isRecentlyFinished && oldStatus.isActive && !hookAlreadyPlayed {
                            self.traceStatusTransition(
                                event: "completion_sound",
                                session: self.sessions[idx],
                                oldStatus: oldStatus,
                                reason: session.subtitle ?? "subtitle=nil"
                            )
                            SoundManager.shared.playTaskComplete()
                        }

                        // Auto-expand when a new ask appears
                        if session.askQuestion != nil && !hadAsk {
                            self.onAskAppeared?()
                        }
                    }
                }

                self.sessions.removeAll { session in
                    if !activeIds.contains(session.id) {
                        self.knownSessionIds.remove(session.id)
                        islandTrace(
                            "row-remove",
                            "agent=\(session.agentType.rawValue) id=\(session.id) pid=\(session.pid)"
                            + " reason=\(self.dropReason(for: session))"
                        )
                        return true
                    }
                    return false
                }

                // Sort: running first, then done/error, then idle
                // Within same priority, most recently active first
                self.sessions.sort { a, b in
                    let order: [AgentStatus: Int] = [.running: 0, .waiting: 0, .justFinished: 1, .done: 1, .error: 1, .idle: 2]
                    let oa = order[a.status] ?? 2
                    let ob = order[b.status] ?? 2
                    if oa != ob { return oa < ob }
                    return a.lastUpdated > b.lastUpdated
                }

                // Adaptive polling:
                // - 1s when there are active sessions (running/waiting)
                // - 3s when everything is idle
                let hasActiveSession = self.sessions.contains { session in
                    session.status == .running || session.status == .waiting
                }
                self.rescheduleScanTimer(interval: hasActiveSession ? 1.0 : 3.0)
            }
        }
    }

    private func stableCompletionMarker(for session: AgentSession) -> String? {
        if let marker = session.completionMarker, !marker.isEmpty {
            return marker
        }
        guard session.status.isRecentlyFinished else { return nil }

        let task = session.taskName.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = (session.lastUserMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let assistant = (session.lastAssistantMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return "fallback:\(session.agentType.rawValue):\(session.id):\(task):\(user):\(assistant)"
    }

    /// The Stop hook fires before Claude's jsonl has necessarily flushed the
    /// assistant end-turn entry, so the first completion marker we see can be
    /// a temporary `hook-stop:*` value. If the user clicks the finished card
    /// immediately, we acknowledge that temporary marker. On the next scan,
    /// Claude may report the exact same completed turn with a different stable
    /// marker (assistant uuid / timestamp / fallback marker), which used to
    /// resurrect the dismissed card. When the visible completion content still
    /// matches, promote the acknowledged hook marker to the stable transcript
    /// marker so the completion stays dismissed.
    private func promoteAcknowledgedHookCompletionIfNeeded(
        existing: AgentSession,
        incoming: AgentSession,
        incomingCompletionMarker: String?
    ) {
        guard let acknowledged = existing.acknowledgedCompletionMarker,
              acknowledged.hasPrefix("hook-stop:"),
              existing.completionMarker == acknowledged,
              incoming.status.isRecentlyFinished,
              let incomingCompletionMarker,
              completionSignature(for: existing) == completionSignature(for: incoming) else {
            return
        }

        existing.completionMarker = incomingCompletionMarker
        existing.acknowledgedCompletionMarker = incomingCompletionMarker
    }

    private func completionSignature(for session: AgentSession) -> String {
        let task = session.taskName.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = (session.lastUserMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let assistant = (session.lastAssistantMessage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(task)\u{1F}\(user)\u{1F}\(assistant)"
    }

    private func rescheduleScanTimer(interval: TimeInterval) {
        guard abs(currentScanInterval - interval) > 0.01 || scanTimer == nil else { return }
        scanTimer?.invalidate()
        currentScanInterval = interval
        scanTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.scanForSessions()
        }
    }

    private func traceLine(_ line: String) {
        debugLog(line)

        let fm = FileManager.default
        let dir = traceLogURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: traceLogURL.path),
           let size = attrs[.size] as? NSNumber,
           size.intValue > 1_000_000 {
            try? fm.removeItem(at: traceLogURL)
        }

        if !fm.fileExists(atPath: traceLogURL.path) {
            fm.createFile(atPath: traceLogURL.path, contents: nil)
        }

        guard let data = (line + "\n").data(using: .utf8),
              let handle = try? FileHandle(forWritingTo: traceLogURL) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            debugLog("[trace] append failed: \(error.localizedDescription)")
        }
    }

    private func traceStatusTransition(
        event: String,
        session: AgentSession,
        oldStatus: AgentStatus?,
        reason: String
    ) {
        let ts = AgentManager.iso8601TraceFormatter.string(from: Date())
        let safeTask = session.taskName.replacingOccurrences(of: "\n", with: "\\n")
        let safeSubtitle = (session.subtitle ?? "").replacingOccurrences(of: "\n", with: "\\n")
        let safeReason = reason.replacingOccurrences(of: "\n", with: "\\n")
        traceLine("\(ts) [\(event)] agent=\(session.agentType.rawValue) id=\(session.id) task=\(safeTask) old=\(oldStatus?.rawValue ?? "-") new=\(session.status.rawValue) subtitle=\(safeSubtitle) reason=\(safeReason)")
    }

    private func traceParserDecision(
        parser: String,
        source: String,
        status: AgentStatus,
        subtitle: String?,
        reason: String
    ) {
        let ts = AgentManager.iso8601TraceFormatter.string(from: Date())
        let safeSubtitle = (subtitle ?? "").replacingOccurrences(of: "\n", with: "\\n")
        let safeReason = reason.replacingOccurrences(of: "\n", with: "\\n")
        traceLine("\(ts) [parser] parser=\(parser) source=\(source) status=\(status.rawValue) subtitle=\(safeSubtitle) reason=\(safeReason)")
    }

    // MARK: - Claude Code

    private func scanClaudeCodeSessions() -> [AgentSession] {
        var sessions: [AgentSession] = []
        var knownPids: Set<Int32> = []
        // Exclude any short-lived `claude` child we spawned for the
        // /usage probe (otherwise it briefly appears as a phantom row).
        let probePIDs = CLIStatusProbe.currentProbePIDs()

        // Part 1: Standard Claude Code sessions (from session files)
        let sessionsDir = claudeDir.appendingPathComponent("sessions")
        if let files = try? FileManager.default.contentsOfDirectory(
            at: sessionsDir, includingPropertiesForKeys: nil
        ) {
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let pid = (json["pid"] as? NSNumber)?.intValue,
                      let sessionId = json["sessionId"] as? String else {
                    continue
                }

                if probePIDs.contains(Int32(pid)) { continue }

                guard Self.isProcessRunning(pid: Int32(pid)) else {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }

                knownPids.insert(Int32(pid))

                let cwd = json["cwd"] as? String ?? ""
                let startedAt = (json["startedAt"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970 * 1000
                let sessionName = json["name"] as? String
                let taskName = sessionName ?? cwd.components(separatedBy: "/").last ?? "Claude session"

                // After /clear, Claude Code creates a new conversation (new
                // JSONL) but the session file keeps the id from process start.
                // Only a hook can say which conversation this process moved to,
                // and hooks do report it (with `$PPID`).
                //
                // This used to guess "newest JSONL in the directory". That is
                // what made a live row wear a dead agent's conversation — and
                // its unanswered question — forever, because a dead agent's
                // transcript stays newest. No guess now: without a report we
                // keep the id from the session file, which is always correct at
                // process start.
                let activeId = AgentManager.conversationForPid(
                    Int32(pid),
                    owners: conversationOwnersSnapshot()
                ) ?? sessionId
                let state = readSessionState(sessionId: activeId)
                let terminal = detectTerminalForProcess(pid: Int32(pid))

                sessions.append(AgentSession(
                    id: activeId,
                    agentType: .claudeCode,
                    pid: Int32(pid),
                    taskName: taskName,
                    subtitle: state.subtitle,
                    status: state.status,
                    terminalApp: terminal,
                    workingDirectory: cwd,
                    startDate: Date(timeIntervalSince1970: startedAt / 1000),
                    askQuestion: state.askQuestion,
                    askOptions: state.askOptions,
                    lastUserMessage: state.lastUserMessage,
                    lastAssistantMessage: state.lastAssistantMessage,
                    completionMarker: state.completionMarker
                ))
            }
        }

        // Part 2: Embedded Claude Code (Cursor, VS Code extensions)
        // These don't write session files, so discover via process scanning
        let embeddedPids = findEmbeddedClaudeProcesses()
        for pid in embeddedPids where !knownPids.contains(pid) && !probePIDs.contains(pid) {
            let cwd = getProcessCWD(pid: pid)
            let taskName = cwd.flatMap { ($0 as NSString).lastPathComponent } ?? "Claude session"
            let terminal = detectTerminalForProcess(pid: pid)

            // Try to find JSONL for state by matching CWD to projects dir
            var state = SessionState(status: .running, subtitle: "Working...")
            if let cwd = cwd {
                let projectKey = cwd.replacingOccurrences(of: "/", with: "-")
                let projectDir = claudeDir.appendingPathComponent("projects").appendingPathComponent(projectKey)
                if let jsonlFiles = try? FileManager.default.contentsOfDirectory(at: projectDir, includingPropertiesForKeys: [.contentModificationDateKey]),
                   let newest = jsonlFiles.filter({ $0.pathExtension == "jsonl" })
                    .sorted(by: { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast >
                        (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast })
                    .first {
                    state = parseLastMessage(from: newest)
                }
            }

            sessions.append(AgentSession(
                id: "embedded-claude-\(pid)",
                agentType: .claudeCode,
                pid: pid,
                taskName: taskName,
                subtitle: state.subtitle,
                status: state.status,
                terminalApp: terminal,
                workingDirectory: cwd,
                lastUserMessage: state.lastUserMessage,
                lastAssistantMessage: state.lastAssistantMessage,
                completionMarker: state.completionMarker
            ))
        }

        return sessions
    }

    /// Find claude processes running inside editors (Cursor, VS Code)
    private func findEmbeddedClaudeProcesses() -> [Int32] {
        let task = Process()
        task.launchPath = "/bin/ps"
        task.arguments = ["-axo", "pid,comm"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard let output = String(data: data, encoding: .utf8) else { return [] }

            return output.components(separatedBy: "\n").compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let parts = trimmed.split(separator: " ", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                let comm = String(parts[1])
                let isClaudeMatch = comm.hasSuffix("/claude") || comm == "claude"
                let isEmbedded = comm.contains(".cursor/") || comm.contains(".vscode/") || comm.contains("extensions/")
                if isClaudeMatch && isEmbedded {
                    return Int32(parts[0])
                }
                return nil
            }
        } catch {
            return []
        }
    }

    struct SessionState {
        var status: AgentStatus
        var subtitle: String?
        var askQuestion: String?
        var askOptions: [(label: String, description: String)]?
        var lastUserMessage: String?
        var lastAssistantMessage: String?
        var completionMarker: String?
        var usageInfo: UsageInfo?
    }

    private func readSessionState(sessionId: String) -> SessionState {
        let projectsDir = claudeDir.appendingPathComponent("projects")
        guard let projectDirs = try? FileManager.default.contentsOfDirectory(
            at: projectsDir, includingPropertiesForKeys: nil
        ) else { return SessionState(status: .idle) }

        for projectDir in projectDirs {
            let jsonlFile = projectDir.appendingPathComponent("\(sessionId).jsonl")
            if FileManager.default.fileExists(atPath: jsonlFile.path) {
                return parseLastMessage(from: jsonlFile)
            }
        }

        // No JSONL file = session at prompt, no conversation started yet
        return SessionState(status: .idle)
    }

    /// Exposed as `internal` so ParserTests.swift can drive it with
    /// synthetic jsonl fixtures and assert against the result.
    func parseLastMessage(from file: URL) -> SessionState {
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            return SessionState(status: .running)
        }
        defer { handle.closeFile() }

        let fileSize = handle.seekToEndOfFile()

        // Parse all entries from tail: recent (for status) + userMsg search
        // Use 128KB for user message search, tool_result entries can be very large
        let bigReadSize: UInt64 = min(fileSize, 131072)
        handle.seek(toFileOffset: fileSize - bigReadSize)
        let tailData = handle.readDataToEndOfFile()

        guard let tail = String(data: tailData, encoding: .utf8) else {
            return SessionState(status: .running)
        }

        let allLines = tail.components(separatedBy: "\n").filter { !$0.isEmpty }

        // Turn-end signal (authoritative): Claude Code writes a `system`
        // entry with `subtype: "stop_hook_summary"` when the main agent's
        // Stop hook has fired. If this entry is at the TAIL of the jsonl
        // (no user/assistant entries after it), the turn is definitively
        // ended. This handles the case where Claude Code sometimes fails
        // to write the assistant's final `stop_reason: end_turn` field.
        //
        // We walk the tail from the end, skipping other system/meta
        // entries. If we reach a stop_hook_summary before any
        // user/assistant entry, turn ended.
        let hasTrailingStopHookSummary: Bool = {
            for line in allLines.reversed() {
                guard let data = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let type = json["type"] as? String
                if type == "system" {
                    if (json["subtype"] as? String) == "stop_hook_summary" {
                        return true
                    }
                    continue
                }
                if type == "user" || type == "assistant" {
                    if json["isSidechain"] as? Bool == true { continue }
                    return false
                }
            }
            return false
        }()

        // Collect recent user/assistant messages for status detection.
        // IMPORTANT: skip isSidechain entries — these come from Task subagents
        // sharing the same jsonl file. A subagent's `stop_reason: end_turn`
        // would otherwise be mistaken for the main session completing and
        // trigger a spurious "Just finished" status + completion sound.
        // Reference: Claude Code 2.1.x src/utils/conversationRecovery.ts:424
        // also skips sidechain when walking conversation tips.
        var recent: [(type: String, json: [String: Any])] = []
        for line in allLines.reversed() {
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = json["type"] as? String,
                  type == "user" || type == "assistant" else {
                continue
            }
            if json["isSidechain"] as? Bool == true { continue }
            recent.append((type, json))
            if recent.count >= 8 { break }
        }

        guard !recent.isEmpty else { return SessionState(status: .running) }

        // Find user's latest text message. Skip sidechain (subagent prompts)
        // for the same reason as the recent loop above.
        //
        // Long-running sessions can have multi-hundred-KB tool_result blocks
        // (huge greps, file reads, build logs) sitting between the most
        // recent user text and the tail. The 128KB initial window then
        // contains zero text user entries and lastUserMessage comes back
        // nil — the row visibly loses its middle line. To handle that, if
        // the initial window misses, slide the read backward in 128KB
        // increments up to a 1MB hard cap.
        func scanForLastUserText(in lines: [String]) -> String? {
            for line in lines.reversed() {
                guard let data = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      json["type"] as? String == "user",
                      json["isSidechain"] as? Bool != true,
                      let msg = json["message"] as? [String: Any] else { continue }
                let content = msg["content"]
                if let text = content as? String {
                    return "You: \(String(text.prefix(50)))"
                }
                if let arr = content as? [[String: Any]] {
                    let hasToolResult = arr.contains { $0["type"] as? String == "tool_result" }
                    if hasToolResult { continue }
                    if let textBlock = arr.first(where: { $0["type"] as? String == "text" }),
                       let text = textBlock["text"] as? String {
                        return "You: \(String(text.prefix(50)))"
                    }
                }
            }
            return nil
        }

        let lastUserMsg: String? = {
            if let hit = scanForLastUserText(in: allLines) { return hit }

            // Fallback: slide a non-overlapping 128KB window further back
            // in the file, up to a 1MB total cap. Each iteration reads
            // exactly the next 128KB chunk (NOT cumulative — the previous
            // version re-read every byte from the new offset to EOF, so
            // iteration 7 alone read ~1MB and the cumulative fallback
            // touched ~4.5MB of bytes in the worst case). Peak transient
            // allocation per iter is now ~128KB instead of ~1MB.
            //
            // Boundary correctness: we track `highWaterMark` as the
            // absolute file offset just past the last `\n` we've seen.
            // The first `\n` in the initial 128KB tail bounds it; each
            // subsequent chunk reads `[chunkStart, highWaterMark)` so the
            // chunk's last byte is the `\n` we already located, meaning
            // no partial trailing line, and the previously-dropped
            // boundary line is now fully captured inside this chunk.
            let chunkBytes: UInt64 = 131072
            let maxTotal: UInt64 = chunkBytes * 8  // ~1MB cap

            // Find the first '\n' offset within the initial tail to seed
            // the high water mark. If the initial read started at file
            // byte 0 (file fits in 128KB), there's nothing further to
            // scan. If there's no '\n' at all in the initial read, the
            // file is one giant line — fallback can't help.
            guard fileSize > bigReadSize,
                  let initialNlOffset = tailData.firstIndex(of: 0x0A) else {
                return nil
            }
            var highWaterMark: UInt64 = (fileSize - bigReadSize) + UInt64(initialNlOffset) + 1
            var bytesScanned: UInt64 = 0

            while bytesScanned < (maxTotal - bigReadSize) && highWaterMark > 0 {
                let chunkStart: UInt64 = highWaterMark > chunkBytes ? highWaterMark - chunkBytes : 0
                let bytesToRead = Int(highWaterMark - chunkStart)
                handle.seek(toFileOffset: chunkStart)
                var extData = handle.readData(ofLength: bytesToRead)

                // Drop the partial leading line if we're not at file start.
                // Its end is the first `\n` in this chunk; bytes before it
                // belong to a line whose start is even further left
                // (next iter or beyond).
                var droppedPrefix = 0
                if chunkStart > 0, let nlIdx = extData.firstIndex(of: 0x0A) {
                    droppedPrefix = nlIdx + 1
                    extData = extData.subdata(in: droppedPrefix..<extData.count)
                }

                if let ext = String(data: extData, encoding: .utf8) {
                    let extLines = ext.components(separatedBy: "\n").filter { !$0.isEmpty }
                    if let hit = scanForLastUserText(in: extLines) { return hit }
                }

                bytesScanned += UInt64(bytesToRead)

                if chunkStart == 0 {
                    break  // reached file start
                }
                if droppedPrefix == 0 {
                    // No `\n` found in this 128KB chunk → it's all one
                    // pathological mega-line. Bail rather than loop.
                    break
                }
                highWaterMark = chunkStart + UInt64(droppedPrefix)
            }
            return nil
        }()

        // Find assistant's latest text response
        let lastAssistantMsg: String? = {
            for entry in recent where entry.type == "assistant" {
                if let msg = entry.json["message"] as? [String: Any],
                   let contentArray = msg["content"] as? [[String: Any]] {
                    if let textContent = contentArray.last(where: { $0["type"] as? String == "text" }),
                       let text = textContent["text"] as? String {
                        return String(text.prefix(80))
                    }
                }
            }
            return nil
        }()

        func decided(status: AgentStatus, subtitle: String? = nil, reason: String, askQuestion: String? = nil, askOptions: [(label: String, description: String)]? = nil, completionMarker: String? = nil) -> SessionState {
            traceParserDecision(
                parser: "claude",
                source: file.lastPathComponent,
                status: status,
                subtitle: subtitle,
                reason: reason
            )
            return SessionState(
                status: status,
                subtitle: subtitle,
                askQuestion: askQuestion,
                askOptions: askOptions,
                lastUserMessage: lastUserMsg,
                lastAssistantMessage: lastAssistantMsg,
                completionMarker: completionMarker
            )
        }

        // Claude can terminate a turn with an API/auth/quota failure
        // without writing stop_hook_summary. In that case the tail often
        // contains a synthetic assistant error message (isApiErrorMessage)
        // and/or a trailing `system subtype=api_error`. Treat that as a
        // terminal error rather than leaving the session stuck in running.
        let trailingApiError: (subtitle: String?, reason: String)? = {
            func assistantErrorText(from json: [String: Any]) -> String? {
                guard let message = json["message"] as? [String: Any],
                      let content = message["content"] as? [[String: Any]] else { return nil }
                return content.last(where: { $0["type"] as? String == "text" })
                    .flatMap { $0["text"] as? String }
                    .map { String($0.prefix(80)) }
            }

            func apiErrorSummary(from json: [String: Any]) -> String? {
                if let error = json["error"] as? String, !error.isEmpty {
                    return error.replacingOccurrences(of: "_", with: " ")
                }
                if let error = json["error"] as? [String: Any] {
                    if let type = error["type"] as? String, !type.isEmpty {
                        return type.replacingOccurrences(of: "_", with: " ")
                    }
                    if let cause = error["cause"] as? [String: Any],
                       let code = cause["code"] as? String, !code.isEmpty {
                        return code.replacingOccurrences(of: "_", with: " ")
                    }
                }
                if let cause = json["cause"] as? [String: Any],
                   let code = cause["code"] as? String, !code.isEmpty {
                    return code.replacingOccurrences(of: "_", with: " ")
                }
                return nil
            }

            for line in allLines.reversed() {
                guard let data = line.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let type = json["type"] as? String else { continue }

                if type == "assistant" {
                    if json["isSidechain"] as? Bool == true { continue }
                    guard json["isApiErrorMessage"] as? Bool == true else { return nil }
                    let subtitle = assistantErrorText(from: json) ?? apiErrorSummary(from: json) ?? "Claude API error"
                    let reason = "assistant synthetic api error=\(apiErrorSummary(from: json) ?? "unknown")"
                    return (subtitle, reason)
                }
                if type == "user" {
                    if json["isSidechain"] as? Bool == true { continue }
                    return nil
                }
                if type == "system" {
                    let subtype = json["subtype"] as? String
                    if subtype == "turn_duration" { continue }
                    if subtype == "api_error" {
                        let subtitle = apiErrorSummary(from: json) ?? "Claude API error"
                        let reason = "system api_error code=\(apiErrorSummary(from: json) ?? "unknown")"
                        return (subtitle, reason)
                    }
                    continue
                }
            }
            return nil
        }()

        // Authoritative turn-end marker: Claude Code wrote a
        // `system.stop_hook_summary` after the last user/assistant entry.
        // This is stronger than stop_reason, which can be missing or wrong.
        if hasTrailingStopHookSummary {
            let lastAssistantEntry = recent.first(where: { $0.type == "assistant" })
            let marker: String? = {
                if let entry = lastAssistantEntry {
                    if let uuid = entry.json["uuid"] as? String { return uuid }
                    if let msg = entry.json["message"] as? [String: Any],
                       let id = msg["id"] as? String { return id }
                    if let ts = entry.json["timestamp"] as? String { return "claude-stop-hook:\(ts)" }
                }
                return nil
            }()
            return decided(
                status: .justFinished,
                reason: "trailing system stop_hook_summary — main agent Stop hook ran",
                completionMarker: marker
            )
        }

        if let trailingApiError {
            return decided(
                status: .error,
                subtitle: trailingApiError.subtitle,
                reason: trailingApiError.reason
            )
        }

        var sawIntermediateAssistant = false

        for (index, entry) in recent.enumerated() {
            if entry.type == "user" {
                let content = entry.json["message"] as? [String: Any]
                let contentValue = content?["content"]
                let isToolResult: Bool
                if let arr = contentValue as? [[String: Any]] {
                    isToolResult = arr.contains { $0["type"] as? String == "tool_result" }
                } else {
                    isToolResult = false
                }

                let isInterrupted: Bool = {
                    if let text = contentValue as? String {
                        return text.contains("interrupted")
                    }
                    if let arr = contentValue as? [[String: Any]] {
                        return arr.contains { item in
                            (item["text"] as? String)?.contains("interrupted") == true
                        }
                    }
                    return false
                }()
                if isInterrupted {
                    return decided(status: .idle, reason: "user interrupt marker")
                }

                if isToolResult {
                    if let prev = recent.dropFirst(index + 1).first(where: { $0.type == "assistant" }),
                       let msg = prev.json["message"] as? [String: Any],
                       let contentArray = msg["content"] as? [[String: Any]],
                       let toolUse = contentArray.last(where: { $0["type"] as? String == "tool_use" }),
                       let toolName = toolUse["name"] as? String {
                        let input = toolUse["input"] as? [String: Any]
                        return decided(
                            status: .running,
                            subtitle: describeToolUsage(tool: toolName, input: input),
                            reason: "user tool_result after assistant tool_use=\(toolName)"
                        )
                    }
                    return decided(status: .running, subtitle: "Working...", reason: "user tool_result without matching tool_use")
                }

                return decided(status: .running, subtitle: "Thinking...", reason: "latest decisive entry is plain user message")
            }

            if entry.type == "assistant",
               let message = entry.json["message"] as? [String: Any] {
                let stopReason = message["stop_reason"] as? String

                if stopReason == "end_turn" {
                    let marker = (entry.json["uuid"] as? String)
                        ?? (message["id"] as? String)
                        ?? ((entry.json["timestamp"] as? String).map { "claude-end-turn:\($0)" })
                    return decided(status: .justFinished, reason: "assistant stop_reason=end_turn", completionMarker: marker)
                } else if stopReason == nil {
                    // A null stop_reason doesn't mean "finished". Claude
                    // Code writes intermediate text messages (e.g. "let
                    // me check X" narration before a tool call) with
                    // stop_reason=null too — skipping past is correct
                    // here. Turn-end detection for the "stop_reason
                    // never got written" edge case is handled further
                    // up via the trailing `system subtype=stop_hook_summary`
                    // check, which is the authoritative Claude Code
                    // turn-end marker.
                    sawIntermediateAssistant = true
                    continue
                } else if stopReason == "tool_use" {
                    if let contentArray = message["content"] as? [[String: Any]],
                       let toolUse = contentArray.last(where: { $0["type"] as? String == "tool_use" }),
                       let toolName = toolUse["name"] as? String {
                        let input = toolUse["input"] as? [String: Any]

                        if toolName == "AskUserQuestion" {
                            let hooksEnabled = UserDefaults.standard.bool(forKey: "askHooksEnabled")
                            if hooksEnabled {
                                return decided(status: .waiting, subtitle: "Waiting for answer...", reason: "assistant AskUserQuestion while hooks enabled")
                            }
                            let question = extractQuestion(from: input)
                            let options = extractOptions(from: input)
                            return decided(
                                status: .waiting,
                                subtitle: question,
                                reason: "assistant AskUserQuestion",
                                askQuestion: question,
                                askOptions: options
                            )
                        }

                        if toolName == "ExitPlanMode" {
                            return decided(
                                status: .waiting,
                                subtitle: "Waiting for plan approval...",
                                reason: "assistant ExitPlanMode — plan awaiting user review"
                            )
                        }

                        if toolName == "EnterPlanMode" {
                            return decided(
                                status: .waiting,
                                subtitle: "Entering plan mode...",
                                reason: "assistant EnterPlanMode — awaiting user consent"
                            )
                        }
                        // (Removed: time-based "Awaiting permission" heuristic.
                        // It used to flip any tool_use older than 6s (Bash/Agent)
                        // or 2s (other tools) to .waiting on the assumption that
                        // long-stale tool_uses meant Claude was blocked on a
                        // permission prompt. That assumption is wrong now that
                        // we have real PermissionRequest hooks installed:
                        //   - if a tool is genuinely awaiting permission, the
                        //     /permission hook fires synchronously and the
                        //     pendingPermissions banner pops up directly
                        //   - if a Bash command legitimately takes 30+ seconds
                        //     (xcodebuild, npm install, test runs) the old
                        //     heuristic mislabeled it as "Awaiting permission"
                        //     even though nothing was waiting on the user.
                        // The hook path is now the only source of truth for
                        // pending-permission detection.)
                        return decided(
                            status: .running,
                            subtitle: describeToolUsage(tool: toolName, input: input),
                            reason: "assistant stop_reason=tool_use name=\(toolName)"
                        )
                    }
                    return decided(status: .running, subtitle: "Working...", reason: "assistant stop_reason=tool_use without tool payload")
                }
            }
        }

        if sawIntermediateAssistant {
            return decided(status: .running, subtitle: "Thinking...", reason: "only intermediate assistant entries with stop_reason=nil in recent tail")
        }

        return decided(status: .running, reason: "fallback running with no decisive recent entry")
    }

    private func describeToolUsage(tool: String, input: [String: Any]?) -> String {
        guard let input = input else { return tool }
        switch tool {
        case "Bash":
            if let cmd = input["command"] as? String {
                return "$ \(String(cmd.prefix(40)))"
            }
        case "Read":
            if let path = input["file_path"] as? String {
                return "Read \((path as NSString).lastPathComponent)"
            }
        case "Write":
            if let path = input["file_path"] as? String {
                return "Write \((path as NSString).lastPathComponent)"
            }
        case "Edit":
            if let path = input["file_path"] as? String {
                return "Edit \((path as NSString).lastPathComponent)"
            }
        case "Grep":
            if let pattern = input["pattern"] as? String {
                return "Grep \"\(String(pattern.prefix(30)))\""
            }
        case "Glob":
            if let pattern = input["pattern"] as? String {
                return "Glob \(pattern)"
            }
        case "Agent":
            if let desc = input["description"] as? String {
                return "Agent: \(String(desc.prefix(30)))"
            }
        case "AskUserQuestion":
            return extractQuestion(from: input) ?? "Asking..."
        case "WebSearch":
            if let query = input["query"] as? String {
                return "Search: \(String(query.prefix(30)))"
            }
        case "WebFetch":
            if let url = input["url"] as? String {
                return "Fetch: \(String(url.prefix(30)))"
            }
        default:
            break
        }
        return tool
    }

    private func extractQuestion(from input: [String: Any]?) -> String? {
        guard let input = input,
              let questions = input["questions"] as? [[String: Any]],
              let first = questions.first,
              let question = first["question"] as? String else {
            return nil
        }
        return question
    }

    private func extractOptions(from input: [String: Any]?) -> [(label: String, description: String)]? {
        guard let input = input,
              let questions = input["questions"] as? [[String: Any]],
              let first = questions.first,
              let options = first["options"] as? [[String: Any]] else {
            return nil
        }
        return options.compactMap { opt in
            guard let label = opt["label"] as? String else { return nil }
            let desc = opt["description"] as? String ?? ""
            return (label: label, description: desc)
        }
    }

    // MARK: - CodeBuddy

    /// CodeBuddy keeps one session file per live process at
    /// `~/.codebuddy/sessions/<pid>.json` — the same shape and layout as
    /// Claude Code's, including `pid`, `sessionId` and `cwd`. On `/clear`
    /// the file is rewritten in place: same pid, new session id. Re-reading
    /// it every scan therefore self-heals without any "newest transcript"
    /// guessing, and two CodeBuddy processes in the same directory stay two
    /// distinct sessions.
    ///
    /// There is no transcript parser for CodeBuddy: its jsonl uses a
    /// different schema (`message`/`function_call`/`reasoning`, ms epoch)
    /// and status comes from hooks anyway. A newly discovered session is
    /// `.idle` until its first hook event — defaulting to `.running` would
    /// leave a permanently spinning row for a session that is merely open.
    /// Trae CN: polled from snapshot tags — no hooks are involved (ADR 0004).
    /// A turn with a `before-chat-turn` tag but no matching `after-` is still
    /// running; the newest `after-` is the turn that just finished.
    private func scanTraeSessions() -> [AgentSession] {
        let now = Date()
        let launchedAt = monitorStartedAt
        // A finished turn stays on the card for ten minutes, then the session
        // is dropped so old work doesn't accumulate in the list.
        let staleAfter: TimeInterval = 600
        // A session left in `running` by a crash or a sleep should not show up
        // as live work hours later.
        let liveWindow: TimeInterval = 1800

        return TraeSnapshotReader.readAll().compactMap { snapshot in
            let status: AgentStatus
            if snapshot.running {
                guard let activity = snapshot.lastActivityAt,
                      now.timeIntervalSince(activity) < liveWindow else { return nil }
                status = .running
            } else if let finishedAt = snapshot.finishedAt,
                      finishedAt > launchedAt,
                      now.timeIntervalSince(finishedAt) < staleAfter {
                status = .justFinished
            } else {
                return nil
            }

            // Missing workspace is expected when the session never touched the
            // sandbox; degrade to a bare name instead of dropping the card.
            let name = snapshot.workspace
                .map { ($0 as NSString).lastPathComponent }
                ?? "Trae"

            return AgentSession(
                id: "trae-\(snapshot.sessionId)",
                agentType: .trae,
                pid: 0,
                taskName: name,
                subtitle: snapshot.workspace,
                status: status,
                terminalApp: "Trae CN",
                workingDirectory: snapshot.workspace,
                completionMarker: snapshot.finishedTurnId
            )
        }
    }

    // MARK: - WorkBuddy (GUI, polled — ADR 0011)

    /// mtime+size of the database and its WAL, used to skip the query when
    /// nothing has been written. The GUI polls far more often than that.
    private var workBuddyDBStamp: String?
    /// callId → question text. Keeps the transcript out of the 1 s loop.
    private var workBuddyQuestionCache: [String: String?] = [:]
    /// Bounds `workBuddyQuestionCache`: a callId is never reused, so without a
    /// cap the dictionary grows for the life of the process.
    private static let workBuddyQuestionCacheLimit = 512

    /// WorkBuddy is a GUI over the CodeBuddy CLI. Its question tool dispatches
    /// no hook at all (`PreToolUse` and `PermissionRequest` were both measured
    /// silent, see `docs/workbuddy-dumate-investigation.md` §4), so the only
    /// observable state is the GUI's own SQLite table. `pending` means "the
    /// GUI is waiting for the user" — it covers both a permission prompt and a
    /// question, so the copy must never claim it is a permission request.
    private func scanWorkBuddySessions() -> [AgentSession] {
        let now = Date()
        let launchedAt = monitorStartedAt
        let staleAfter: TimeInterval = 600
        let liveWindow: TimeInterval = 1800

        guard let stamp = workBuddyDatabaseStamp() else { return [] }
        if stamp == workBuddyDBStamp,
           let cached = workBuddyLastSessions, now.timeIntervalSince(cached.at) < 30 {
            return cached.sessions
        }

        let rows = workBuddyRows()
        var result: [AgentSession] = []

        for row in rows {
            guard let id = row["id"] as? String,
                  let rawStatus = row["status"] as? String,
                  let updatedAt = (row["updated_at"] as? NSNumber)?.doubleValue else { continue }
            let activity = Date(timeIntervalSince1970: updatedAt / 1000)
            let cwd = row["cwd"] as? String
            let title = (row["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

            let status: AgentStatus
            switch rawStatus {
            case "pending":
                guard now.timeIntervalSince(activity) < liveWindow else { continue }
                status = .waiting
            case "working":
                // A crash or a sleep can leave a row in `working` forever
                // (one such row dates from 2026-09-26), so the activity
                // window is the only thing that keeps it off the list.
                guard now.timeIntervalSince(activity) < liveWindow else { continue }
                status = .running
            case "completed":
                guard activity > launchedAt,
                      now.timeIntervalSince(activity) < staleAfter else { continue }
                status = .justFinished
            default:
                continue
            }

            let name = cwd.map { ($0 as NSString).lastPathComponent } ?? "WorkBuddy"
            let question = status == .waiting ? workBuddyQuestion(sessionId: id) : nil

            result.append(AgentSession(
                id: "workbuddy-\(id)",
                agentType: .workBuddy,
                pid: 0,
                taskName: name.isEmpty ? "WorkBuddy" : name,
                subtitle: title?.isEmpty == false ? title : cwd,
                status: status,
                terminalApp: "WorkBuddy",
                workingDirectory: cwd,
                askQuestion: question ?? (status == .waiting ? "Waiting for your answer" : nil),
                completionMarker: status == .justFinished ? "workbuddy-\(id)-\(Int(updatedAt))" : nil
            ))
        }

        workBuddyDBStamp = stamp
        workBuddyLastSessions = (result, now)
        return result
    }

    /// Cached copy of the previous scan result, so a database that has not been
    /// written to since the last poll costs one `stat` instead of a query.
    private var workBuddyLastSessions: (sessions: [AgentSession], at: Date)?

    private func workBuddyDatabaseStamp() -> String? {
        let path = ("~/.workbuddy/workbuddy.db" as NSString).expandingTildeInPath
        var parts: [String] = []
        for suffix in ["", "-wal"] {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path + suffix),
                  let modified = attrs[.modificationDate] as? Date,
                  let size = attrs[.size] as? NSNumber else { return nil }
            parts.append("\(modified.timeIntervalSince1970):\(size.intValue)")
        }
        return parts.joined(separator: "|")
    }

    private func workBuddyRows() -> [[String: Any]] {
        let dbPath = ("~/.workbuddy/workbuddy.db" as NSString).expandingTildeInPath
        let sql = """
        select id, cwd, title, status, updated_at from sessions
        where deleted_at is null
          and status in ('working','pending','completed')
          and updated_at > (strftime('%s','now') * 1000 - 1800000)
        order by updated_at desc limit 5;
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-json", "-cmd", ".timeout 2000", dbPath, sql]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            islandTrace("workbuddy-scan", "sqlite3 spawn failed: \(error.localizedDescription)")
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            islandTrace("workbuddy-scan", "sqlite3 exit=\(process.terminationStatus) bytes=\(data.count)")
            return []
        }
        return rows
    }

    /// The question text lives in the transcript, not in the database. Only the
    /// last `AskUserQuestion` call that has no matching result is the live one.
    private func workBuddyQuestion(sessionId: String) -> String? {
        guard let callId = workBuddyPendingCallId(sessionId: sessionId) else { return nil }
        if let cached = workBuddyQuestionCache[callId] { return cached }
        let text = workBuddyQuestionText(sessionId: sessionId, callId: callId)
        if workBuddyQuestionCache.count >= AgentManager.workBuddyQuestionCacheLimit {
            // Re-reading the few live transcripts is cheaper than letting this
            // cache grow for days.
            workBuddyQuestionCache.removeAll(keepingCapacity: true)
        }
        workBuddyQuestionCache[callId] = text
        return text
    }

    private func workBuddyTranscriptURL(sessionId: String) -> URL? {
        let root = ("~/.workbuddy/projects" as NSString).expandingTildeInPath
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: root) else { return nil }
        for dir in dirs {
            let candidate = URL(fileURLWithPath: root)
                .appendingPathComponent(dir)
                .appendingPathComponent("\(sessionId).jsonl")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    private func workBuddyTranscriptRows(sessionId: String) -> [[String: Any]]? {
        guard let url = workBuddyTranscriptURL(sessionId: sessionId),
              let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .compactMap { line -> [String: Any]? in
                guard let lineData = line.data(using: .utf8) else { return nil }
                return (try? JSONSerialization.jsonObject(with: lineData)) as? [String: Any]
            }
    }

    private func workBuddyPendingCallId(sessionId: String) -> String? {
        guard let rows = workBuddyTranscriptRows(sessionId: sessionId) else { return nil }
        var answered: Set<String> = []
        for row in rows where row["type"] as? String == "function_call_result" {
            if let callId = row["callId"] as? String { answered.insert(callId) }
        }
        for row in rows.reversed()
        where row["type"] as? String == "function_call" && row["name"] as? String == "AskUserQuestion" {
            guard let callId = row["callId"] as? String, !answered.contains(callId) else { continue }
            return callId
        }
        return nil
    }

    private func workBuddyQuestionText(sessionId: String, callId: String) -> String? {
        guard let rows = workBuddyTranscriptRows(sessionId: sessionId) else { return nil }
        for row in rows.reversed()
        where row["type"] as? String == "function_call" && row["callId"] as? String == callId {
            guard let raw = row["arguments"] as? String,
                  let payload = try? JSONSerialization.jsonObject(
                    with: Data(raw.utf8)) as? [String: Any],
                  let questions = payload["questions"] as? [[String: Any]],
                  let first = questions.first?["question"] as? String else { return nil }
            return first.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    // MARK: - DuMate (GUI over a forked opencode — phase 9)

    /// DuMate is an Electron shell around a forked `opencode`. The question
    /// tool keeps its pending state in opencode's own SQLite database, and the
    /// answer never leaves the GUI — so the card is read-only, exactly like
    /// WorkBuddy (ADR 0011). A permission request, by contrast, lives only in
    /// the forked server's memory and is **not** observable; nothing here may
    /// claim to be a permission prompt. See
    /// `docs/workbuddy-dumate-investigation.md` §8.
    ///
    /// The database sits under an XDG redirect that carries a per-account user
    /// id (`qianfan_desk_xdg/<userId>/data/opencode/opencode.db`), and that id
    /// rotated once (2026-10-23), so the path is globbed and the newest file
    /// wins — never hardcoded.
    private func scanDuMateSessions() -> [AgentSession] {
        let now = Date()
        let launchedAt = monitorStartedAt
        guard let database = duMateDatabaseURL() else { return [] }
        guard let stamp = duMateDatabaseStamp(database) else { return [] }
        if stamp == duMateDBStamp,
           let cached = duMateLastSessions, now.timeIntervalSince(cached.at) < 30 {
            return cached.sessions
        }

        let questionRows = duMateQuery(Self.duMateQuestionSQL, database: database)
        let turnRows = duMateQuery(Self.duMateTurnSQL, database: database)
        let parsed = Self.parseDuMateSnapshot(
            questionRows: questionRows,
            turnRows: turnRows,
            launchedAt: launchedAt,
            now: now
        )

        let sessions = parsed.map { row -> AgentSession in
            let name = row.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return AgentSession(
                id: "dumate-\(row.sessionId)",
                agentType: .duMate,
                pid: 0,
                taskName: name.isEmpty ? "DuMate" : name,
                subtitle: row.header,
                status: row.status,
                terminalApp: "DuMate",
                workingDirectory: nil,
                askQuestion: row.question
                    ?? (row.status == .waiting ? "Waiting for your answer" : nil),
                completionMarker: row.completionMarker
            )
        }

        duMateDBStamp = stamp
        duMateLastSessions = (sessions, now)
        return sessions
    }

    /// One session's state, already flattened out of the two queries. Kept
    /// separate from `AgentSession` so the merge rules below can be exercised
    /// by the parser tests without a database.
    struct DuMateRow: Equatable {
        var sessionId: String
        var title: String?
        var header: String?
        var status: AgentStatus
        var question: String?
        var completionMarker: String?
    }

    /// A running `question` part is the only "the GUI is waiting for you"
    /// signal DuMate exposes. It is written when the question is asked and
    /// flipped to `completed` when the user answers — measured live on
    /// 2026-10-23 (§8.7 of the investigation).
    private static let duMateQuestionSQL = """
    select p.session_id as session_id,
           s.title as title,
           json_extract(p.data, '$.state.input.questions') as questions,
           p.time_created as created
    from part p join session s on s.id = p.session_id
    where json_extract(p.data, '$.tool') = 'question'
      and json_extract(p.data, '$.state.status') = 'running'
      and p.time_created > (strftime('%s', 'now') * 1000 - 1800000)
    order by p.time_created desc
    limit 5;
    """

    /// One row per assistant message: `time.completed` present means that turn
    /// is over. This is finer-grained than the `status` parts, which are only
    /// UI progress markers (`done`, `search_begin`).
    private static let duMateTurnSQL = """
    select m.session_id as session_id,
           s.title as title,
           json_extract(m.data, '$.time.completed') as completed,
           m.time_updated as updated
    from message m join session s on s.id = m.session_id
    where json_extract(m.data, '$.role') = 'assistant'
      and m.time_updated > (strftime('%s', 'now') * 1000 - 1800000)
    order by m.time_updated desc
    limit 40;
    """

    /// Questions outrank turns: a session whose question is open reports
    /// `.waiting` even though its assistant message is also still incomplete.
    /// Both inputs are ordered newest-first, so the first row for a session is
    /// the one to keep.
    static func parseDuMateSnapshot(questionRows: [[String: Any]],
                                    turnRows: [[String: Any]],
                                    launchedAt: Date,
                                    now: Date) -> [DuMateRow] {
        let liveWindow: TimeInterval = 1800
        let staleAfter: TimeInterval = 600
        var order: [String] = []
        var bySession: [String: DuMateRow] = [:]

        func keep(_ row: DuMateRow) {
            guard bySession[row.sessionId] == nil else { return }
            bySession[row.sessionId] = row
            order.append(row.sessionId)
        }

        for row in questionRows {
            guard let sessionId = row["session_id"] as? String,
                  let createdMs = (row["created"] as? NSNumber)?.doubleValue,
                  now.timeIntervalSince1970 - createdMs / 1000 < liveWindow else { continue }
            let payload = duMateQuestionPayload(row["questions"])
            keep(DuMateRow(
                sessionId: sessionId,
                title: row["title"] as? String,
                header: payload.header,
                status: .waiting,
                question: payload.text,
                completionMarker: nil
            ))
        }

        for row in turnRows {
            guard let sessionId = row["session_id"] as? String,
                  let updatedMs = (row["updated"] as? NSNumber)?.doubleValue else { continue }
            let updated = Date(timeIntervalSince1970: updatedMs / 1000)
            guard now.timeIntervalSince(updated) < liveWindow else { continue }
            if let completedMs = (row["completed"] as? NSNumber)?.doubleValue {
                let finishedAt = Date(timeIntervalSince1970: completedMs / 1000)
                guard finishedAt > launchedAt,
                      now.timeIntervalSince(finishedAt) < staleAfter else { continue }
                keep(DuMateRow(
                    sessionId: sessionId,
                    title: row["title"] as? String,
                    header: nil,
                    status: .justFinished,
                    question: nil,
                    completionMarker: "dumate-\(sessionId)-\(Int(completedMs))"
                ))
            } else {
                keep(DuMateRow(
                    sessionId: sessionId,
                    title: row["title"] as? String,
                    header: nil,
                    status: .running,
                    question: nil,
                    completionMarker: nil
                ))
            }
        }

        return order.compactMap { bySession[$0] }
    }

    /// `questions` holds 1–2 entries; only the first is shown. Listing them all
    /// would draw something that looks answerable, which is the trap recorded
    /// in `SRS.md` §13 6.5. The count goes into the text instead.
    private static func duMateQuestionPayload(_ raw: Any?) -> (text: String?, header: String?) {
        guard let json = raw as? String,
              let data = json.data(using: .utf8),
              let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = items.first,
              let question = first["question"] as? String else { return (nil, nil) }
        var text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if items.count > 1 { text += " (1 of \(items.count))" }
        let header = (first["header"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, header?.isEmpty == false ? header : nil)
    }

    /// Newest database wins: a re-login moves the whole tree to a new user id
    /// and leaves the old one behind.
    private var duMateResolvedDatabase: URL?
    private var duMateDatabaseResolvedAt = Date.distantPast
    private var duMateDBStamp: String?
    private var duMateLastSessions: (sessions: [AgentSession], at: Date)?

    private func duMateDatabaseURL() -> URL? {
        let now = Date()
        if let url = duMateResolvedDatabase,
           now.timeIntervalSince(duMateDatabaseResolvedAt) < 30 { return url }
        let root = ("~/Library/Application Support/qianfan-desktop-app/qianfan_desk_xdg" as NSString)
            .expandingTildeInPath
        var best: (url: URL, modified: Date)?
        for dir in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] {
            let candidate = URL(fileURLWithPath: root)
                .appendingPathComponent(dir)
                .appendingPathComponent("data/opencode/opencode.db")
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: candidate.path),
                  let modified = attrs[.modificationDate] as? Date else { continue }
            if best == nil || modified > best!.modified { best = (candidate, modified) }
        }
        duMateResolvedDatabase = best?.url
        duMateDatabaseResolvedAt = now
        return best?.url
    }

    /// Same throttle as WorkBuddy: `stat` the database and its WAL, and only
    /// shell out when one of them changed.
    private func duMateDatabaseStamp(_ database: URL) -> String? {
        var parts: [String] = []
        for suffix in ["", "-wal"] {
            guard let attrs = try? FileManager.default.attributesOfItem(
                      atPath: database.path + suffix),
                  let modified = attrs[.modificationDate] as? Date,
                  let size = attrs[.size] as? NSNumber else { continue }
            parts.append("\(modified.timeIntervalSince1970):\(size.intValue)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "|")
    }

    /// `mode=ro` is what makes this safe next to a live writer: the fork runs
    /// in WAL mode, and a read-only connection still sees committed-but-not-
    /// checkpointed rows. `immutable=1` would not.
    private func duMateQuery(_ sql: String, database: URL) -> [[String: Any]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [
            "-json", "-cmd", ".timeout 2000",
            "file:\(database.path)?mode=ro",
            sql
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            islandTrace("dumate-scan", "sqlite3 spawn failed: \(error.localizedDescription)")
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            islandTrace("dumate-scan", "sqlite3 exit=\(process.terminationStatus) bytes=\(data.count)")
            return []
        }
        guard !data.isEmpty else { return [] }
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            islandTrace("dumate-scan", "unreadable json bytes=\(data.count)")
            return []
        }
        return rows
    }

    private func scanCodeBuddySessions() -> [AgentSession] {
        let sessionsDir = codebuddyDir.appendingPathComponent("sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: sessionsDir, includingPropertiesForKeys: nil
        ) else { return [] }

        var sessions: [AgentSession] = []
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let record = AgentManager.parseCodeBuddySession(data),
                  Self.isProcessRunning(pid: record.pid) else { continue }

            sessions.append(AgentSession(
                id: record.sessionId,
                agentType: .codebuddy,
                pid: record.pid,
                taskName: record.cwd.components(separatedBy: "/").last ?? "CodeBuddy session",
                status: .idle,
                terminalApp: detectTerminalForProcess(pid: record.pid),
                workingDirectory: record.cwd,
                startDate: Date(timeIntervalSince1970: record.startedAt / 1000)
            ))
        }
        return sessions
    }

    /// Pure parse step for one `sessions/<pid>.json`, extracted so the parser
    /// test harness can cover the malformed / non-interactive branches without
    /// touching the filesystem.
    static func parseCodeBuddySession(_ data: Data) -> CodeBuddySessionRecord? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = (json["pid"] as? NSNumber)?.int32Value,
              let sessionId = json["sessionId"] as? String, !sessionId.isEmpty,
              let cwd = json["cwd"] as? String, !cwd.isEmpty else { return nil }

        // Headless (`-p`) runs write the same file; they have no terminal
        // and never raise prompts, so surfacing them would create phantom
        // rows. Treat a missing field as interactive for forward safety.
        let kind = json["kind"] as? String ?? "interactive"
        guard kind == "interactive" else { return nil }

        let startedAt = (json["startedAt"] as? NSNumber)?.doubleValue ?? 0
        return CodeBuddySessionRecord(pid: pid, sessionId: sessionId, cwd: cwd, startedAt: startedAt)
    }

    // MARK: - CodeArts

    /// Recorded by the CodeArts plugin's heartbeat. Runs on the main queue
    /// because it is driven by a socket callback, not by the scan pass.
    /// The session ids this process used to own, now that a different id has
    /// arrived from it. Pure so ParserTests can pin the rule: the plugin follows
    /// `/new`, so the id it left behind must stop being a row at once instead of
    /// waiting out the 300s report TTL.
    static func replacedCodeArtsSessionIds(
        incoming sessionId: String,
        pid: Int32,
        owned: [(id: String, pid: Int32)]
    ) -> [String] {
        owned.filter { $0.id != sessionId && $0.pid == pid }.map(\.id)
    }

    func registerCodeArtsSession(sessionId: String, pid: Int32, cwd: String?) {
        guard !sessionId.isEmpty, sessionId != "unknown", pid > 0 else { return }
        let isNew = codeArtsRegistryQueue.sync { () -> Bool in
            // One CodeArts process has one live session. `/new` starts another
            // top-level session in the same process and the plugin follows it
            // (`resolveSessionBinding` in coder-island.ts), so the previous id
            // stops beating and its row would otherwise sit on screen for the
            // whole 300s TTL — measured 2026-11-20, three `/new` presses left
            // four rows, one of them frozen at `running` because the session it
            // belonged to was interrupted mid-task and would never emit idle.
            let replaced = AgentManager.replacedCodeArtsSessionIds(
                incoming: sessionId,
                pid: pid,
                owned: codeArtsSessions.map { (id: $0.key, pid: $0.value.pid) }
            )
            for id in replaced {
                codeArtsSessions.removeValue(forKey: id)
                islandTrace(
                    "codearts-session-replaced",
                    "dropped=\(id) incoming=\(sessionId) pid=\(pid)"
                )
            }
            let fresh = codeArtsSessions[sessionId] == nil
            codeArtsSessions[sessionId] = CodeArtsSessionReport(
                pid: pid, cwd: cwd, reportedAt: Date()
            )
            return fresh
        }
        if isNew {
            debugLog("[CodeArts] session appeared id=\(sessionId) pid=\(pid)")
            // The scan runs on its own timer; nudge it so the row shows up now
            // instead of up to three seconds later.
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.scanForSessions()
            }
        }
    }

    private func scanCodeArtsSessions() -> [AgentSession] {
        let snapshot = codeArtsRegistryQueue.sync { () -> [String: CodeArtsSessionReport] in
            let cutoff = Date().addingTimeInterval(-AgentManager.codeArtsReportTTL)
            codeArtsSessions = codeArtsSessions.filter { $0.value.reportedAt >= cutoff }
            return codeArtsSessions
        }

        var sessions: [AgentSession] = []
        for (sessionId, report) in snapshot {
            // A stale beat can outlive the process by a few seconds, so the pid
            // check keeps a CodeArts that already quit from leaving a row behind.
            guard Self.isProcessRunning(pid: report.pid) else { continue }
            sessions.append(AgentSession(
                id: sessionId,
                agentType: .codeArts,
                pid: report.pid,
                taskName: report.cwd?.components(separatedBy: "/").last ?? "CodeArts session",
                // The plugin only reports that the session exists; it says
                // nothing about what is happening inside it. Status comes from
                // the `session.idle` relay, so leave it untouched here the way
                // the CodeBuddy scanner does.
                status: .idle,
                terminalApp: detectTerminalForProcess(pid: report.pid),
                workingDirectory: report.cwd
            ))
        }
        return sessions
    }

    /// Why a row just disappeared, using the vocabulary in `GLOSSARY.md`.
    /// Only CodeArts and ZCode can be attributed precisely: their rows come
    /// from an in-memory registry, so "entry gone" means TTL fired. For every
    /// other platform the scanner merely stopped reporting the session, which
    /// is not a cause.
    private func dropReason(for session: AgentSession) -> String {
        switch session.agentType {
        case .codeArts:
            let registered = codeArtsRegistryQueue.sync { codeArtsSessions[session.id] != nil }
            if !registered { return "ttl" }
            if !Self.isProcessRunning(pid: session.pid) { return "pid-gone" }
            return "unknown"
        case .zcode:
            // No pid check here: the hook's parent is a transient helper of
            // the GUI, so a dead pid says nothing about the conversation.
            let registered = zcodeRegistryQueue.sync { zcodeSessions[session.id] != nil }
            return registered ? "unknown" : "ttl"
        default:
            return "scan-absent"
        }
    }

    // MARK: - ZCode (GUI, hook-fed — ADR 0015)

    /// Recorded for every ZCode hook payload. ZCode has no transcript or
    /// database this app can poll, so the hook stream is the only source of
    /// truth for both existence and status. `eventName` is nil for a
    /// permission payload, otherwise the hook_event_name of a lifecycle event.
    ///
    /// On the first *substantive* event the session row is inserted directly
    /// instead of waiting for the next scan, so the very event that revealed
    /// the session can still land on it (e.g. a `Stop` right after app launch
    /// plays its completion sound instead of dissolving into an idle
    /// placeholder). `SessionStart` deliberately does not create the row:
    /// the client's context compaction announces itself as `SessionStart`
    /// under throwaway session ids — measured 2026-11-20, two of them within
    /// two seconds with zero follow-up events, each one became a phantom row.
    /// A real session proves itself with its first substantive event, which
    /// is also when a row matters.
    func registerZcodeSession(sessionId: String, pid: Int32?, cwd: String?, eventName: String?) {
        guard !sessionId.isEmpty, sessionId != "unknown" else { return }

        let now = Date()
        zcodeRegistryQueue.sync {
            if var existing = zcodeSessions[sessionId] {
                existing.lastEventAt = now
                // Any non-Stop event restarts the linger clock: a new turn
                // after a finished one must not be dropped because the old
                // finishedAt is still set.
                existing.finishedAt = eventName == "Stop" ? now : nil
                zcodeSessions[sessionId] = existing
            } else {
                zcodeSessions[sessionId] = ZcodeSessionReport(
                    pid: pid ?? 0,
                    cwd: cwd,
                    lastEventAt: now,
                    finishedAt: eventName == "Stop" ? now : nil
                )
            }
        }

        var inserted = false
        if eventName != "SessionStart" {
            let insertRow: () -> Bool = {
                guard !self.knownSessionIds.contains(sessionId),
                      !self.sessions.contains(where: { $0.id == sessionId }) else { return false }
                let name = cwd.map { ($0 as NSString).lastPathComponent } ?? "ZCode"
                self.sessions.append(AgentSession(
                    id: sessionId,
                    agentType: .zcode,
                    // pid 0, like Trae and WorkBuddy: every ZCode conversation
                    // reports the SAME hook parent (the app's helper process),
                    // so a nonzero pid would make the pid-based session
                    // resolution merge concurrent conversations into one row.
                    // The id alone is the identity.
                    pid: 0,
                    taskName: name.isEmpty ? "ZCode" : name,
                    status: .idle,
                    terminalApp: "ZCode",
                    workingDirectory: cwd
                ))
                self.knownSessionIds.insert(sessionId)
                islandTrace("row-add", "agent=zcode id=\(sessionId) pid=\(pid ?? 0) source=hook-direct")
                return true
            }
            if Thread.isMainThread {
                inserted = insertRow()
            } else {
                DispatchQueue.main.sync(execute: {
                    inserted = insertRow()
                })
            }
        }

        if inserted {
            debugLog("[ZCode] session appeared id=\(sessionId) pid=\(pid ?? 0)")
            // The scan still has to see the row through the registry so the
            // removal pass does not drop it as scan-absent.
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.scanForSessions()
            }
        }
    }

    /// Builds rows from the ZCode registry. Status is always the `.idle`
    /// placeholder — the hook stream is the status source of truth, and the
    /// merge layer preserves whatever it derived (same contract as CodeBuddy
    /// and CodeArts). The registry only decides how long a row stays:
    /// thirty minutes of event activity, or ten minutes past a finished turn.
    private func scanZcodeSessions() -> [AgentSession] {
        let snapshot = zcodeRegistryQueue.sync { () -> [String: ZcodeSessionReport] in
            let cutoff = Date().addingTimeInterval(-AgentManager.zcodeReportTTL)
            zcodeSessions = zcodeSessions.filter { $0.value.lastEventAt >= cutoff }
            return zcodeSessions
        }

        let now = Date()
        var sessions: [AgentSession] = []
        for (sessionId, report) in snapshot {
            // A finished turn lingers ten minutes, then the row drops — same
            // shape as Trae and WorkBuddy.
            if let finishedAt = report.finishedAt,
               now.timeIntervalSince(finishedAt) >= AgentManager.zcodeFinishedStaleAfter {
                continue
            }

            let name = report.cwd.map { ($0 as NSString).lastPathComponent } ?? "ZCode"
            sessions.append(AgentSession(
                id: sessionId,
                agentType: .zcode,
                // pid 0 — see registerZcodeSession: the hook parent is shared
                // by every conversation, so it is not a session identity.
                pid: 0,
                taskName: name.isEmpty ? "ZCode" : name,
                status: .idle,
                terminalApp: "ZCode",
                workingDirectory: report.cwd
            ))
        }
        return sessions
    }

    // MARK: - Qoder (GUI, hook-fed registry — ADR 0016)

    /// One Qoder session as reported by its hook events. The GUI writes no
    /// transcript a scanner could poll and one app process serves many chats,
    /// so this registry — filled by `applyQoderHookEvent` — is the only place
    /// its state exists (ADR 0016).
    private struct QoderSessionReport {
        var cwd: String?
        var status: AgentStatus
        var subtitle: String?
        var completionMarker: String?
        var lastActivityAt: Date
    }

    /// Hook events arrive on the main queue (socket callback), the scan reads
    /// on a utility queue — same shape as the CodeArts registry.
    private var qoderSessions: [String: QoderSessionReport] = [:]
    /// Guards `qoderSessions`: written from the main queue by Qoder hook
    /// events, read and pruned from the scan queue.
    private let qoderRegistryQueue = DispatchQueue(label: "com.coderisland.qoderRegistry")

    /// Recorded for every Qoder hook event. Runs on the main queue. The Stop
    /// sound plays here, not in the scan: the registry markers carry the
    /// `hook-stop:` prefix, which the merge layer treats as "sound already
    /// played" — the same contract the Claude/CodeBuddy hook path uses.
    func applyQoderHookEvent(
        eventName: String,
        sessionId: String,
        cwd: String?,
        toolName: String?,
        toolInput: [String: Any]?,
        errorMessage: String?
    ) {
        guard !sessionId.isEmpty, sessionId != "unknown" else { return }

        var isNew = false
        var shouldPlayCompletion = false
        qoderRegistryQueue.sync {
            var report = qoderSessions[sessionId] ?? QoderSessionReport(
                cwd: cwd, status: .idle, subtitle: nil, completionMarker: nil, lastActivityAt: Date()
            )
            // The first event for a session may not carry a useful cwd; fill it in
            // whenever one arrives, but never overwrite an existing value — cwd is
            // stable for the life of the session.
            if report.cwd == nil || report.cwd?.isEmpty == true, let cwd, !cwd.isEmpty {
                report.cwd = cwd
            }
            report.lastActivityAt = Date()

            switch eventName {
            case "UserPromptSubmit":
                report.status = .running
                report.subtitle = "Thinking..."
                report.completionMarker = nil
            case "PreToolUse":
                if let toolName, !toolName.isEmpty {
                    report.status = .running
                    report.subtitle = describeToolUsage(tool: toolName, input: toolInput)
                }
            case "PostToolUse":
                report.status = .running
            case "PostToolUseFailure":
                report.status = .running
                report.subtitle = toolName.map { "Error: \($0)" } ?? "Tool error"
            case "Stop":
                let wasActive = report.status.isActive
                report.status = .justFinished
                report.completionMarker = "hook-stop:\(sessionId):\(Date().timeIntervalSince1970)"
                shouldPlayCompletion = wasActive
            case "StopFailure":
                report.status = .error
                if let msg = errorMessage, !msg.isEmpty {
                    report.subtitle = "Stop failed: \(msg)"
                } else {
                    report.subtitle = "Stop failed"
                }
            default:
                // Unknown event names (Qoder adds them between releases) still
                // refresh the activity timestamp above, which keeps a live row
                // from ageing out mid-use.
                break
            }

            isNew = qoderSessions[sessionId] == nil
            qoderSessions[sessionId] = report
        }

        if isNew {
            debugLog("[Qoder] session appeared id=\(sessionId.prefix(8)) cwd=\(cwd ?? "nil")")
        }
        if shouldPlayCompletion {
            SoundManager.shared.playTaskComplete()
        }
        // The scan runs on its own timer; nudge it so the row shows up now
        // instead of up to three seconds later.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.scanForSessions()
        }
    }

    /// Builds rows from the hook-event registry and prunes it. A session the
    /// GUI stopped reporting ages out of both the list and the registry, so a
    /// hundred old chats never accumulate.
    private func scanQoderSessions() -> [AgentSession] {
        let now = Date()
        // A finished turn stays on the card for ten minutes, then the session
        // is dropped — same window as Trae (ADR 0004).
        let staleAfter: TimeInterval = 600
        // A `running` row left behind by a dead GUI or a machine sleep should
        // not show up as live work hours later.
        let liveWindow: TimeInterval = 1800

        var result: [AgentSession] = []
        // Snapshot and prune in one critical section: Qoder hook events write
        // this registry from the main queue while the scan reads it here.
        // Pruning during a live iteration is avoided by building a snapshot;
        // the copy is cheap — COW, and most scans prune nothing.
        let entries: [(String, QoderSessionReport)] = qoderRegistryQueue.sync {
            var snapshot: [(String, QoderSessionReport)] = []
            for (sessionId, report) in qoderSessions {
                if now.timeIntervalSince(report.lastActivityAt) >= liveWindow {
                    qoderSessions.removeValue(forKey: sessionId)
                } else {
                    snapshot.append((sessionId, report))
                }
            }
            return snapshot
        }
        for (sessionId, report) in entries {
            let idle = now.timeIntervalSince(report.lastActivityAt)

            let status: AgentStatus
            switch report.status {
            case .running, .waiting:
                status = report.status
            case .justFinished, .error:
                guard idle < staleAfter else { continue }
                status = report.status
            default:
                // An idle GUI chat between turns: show it while it is recent,
                // drop it once it has been quiet for a while — Trae's model.
                guard idle < staleAfter else { continue }
                status = .idle
            }

            // Missing cwd is expected for a session whose first event carried
            // no path; degrade to a bare name instead of dropping the row.
            let name = report.cwd.map { ($0 as NSString).lastPathComponent } ?? "Qoder"

            result.append(AgentSession(
                id: "qoder-\(sessionId)",
                agentType: .qoder,
                pid: 0,
                taskName: name,
                subtitle: report.subtitle,
                status: status,
                terminalApp: "Qoder CN",
                workingDirectory: report.cwd,
                completionMarker: report.completionMarker
            ))
        }
        return result
    }

    // MARK: - Codex

    private func scanCodexSessions() -> [AgentSession] {
        // 混合策略：
        // 1. Codex Desktop session: 只在 app-server 进程在运行时才显示，取最新的一个
        // 2. CLI codex session: 从运行中的 codex 进程发现，每个进程一个 session

        let allCodexPids = findProcesses(named: ["codex"])
        guard !allCodexPids.isEmpty else { return [] }

        // 判断 Codex Desktop app-server 是否在运行
        let desktopRunning = allCodexPids.contains { pid in
            getProcessArgs(pid: pid).contains("app-server")
        }

        // 找出 CLI agent 进程（排除 app-server / Electron Helper / 我们自己的 usage probe 子进程）
        let probePIDs = CLIStatusProbe.currentProbePIDs()
        let cliAgentPids = allCodexPids.filter { pid in
            if probePIDs.contains(pid) { return false }
            let args = getProcessArgs(pid: pid)
            return !args.contains("app-server") && !args.contains("Codex Helper")
        }

        // 从 sqlite 读取 session 信息（用于匹配和状态检测）
        let dbPath = codexDir.appendingPathComponent("state_5.sqlite").path
        let threads = readCodexThreads(dbPath: dbPath)

        var sessions: [AgentSession] = []
        var usedSessionIds: Set<String> = []

        // --- Part 1: Codex Desktop session ---
        if desktopRunning {
            if let desktopThread = threads.first(where: { $0.source == "vscode" }),
               FileManager.default.fileExists(atPath: desktopThread.rolloutPath) {
                let state = parseCodexState(from: desktopThread.rolloutPath)
                if !shouldShowDesktopCodexThread(thread: desktopThread, state: state) {
                    usedSessionIds.insert(desktopThread.id)
                } else {
                    sessions.append(AgentSession(
                        id: desktopThread.id,
                        agentType: .codex,
                        pid: 0,
                        taskName: cleanCodexThreadName(desktopThread.title),
                        subtitle: state.subtitle,
                        status: state.status,
                        terminalApp: "Codex",
                        workingDirectory: desktopThread.cwd,
                        startDate: desktopThread.createdAt,
                        lastUserMessage: state.lastUserMessage,
                        lastAssistantMessage: state.lastAssistantMessage,
                        usageInfo: state.usageInfo
                    ))
                    usedSessionIds.insert(desktopThread.id)
                }
            }
        }

        // --- Part 2: CLI codex sessions (每个进程一个) ---
        // 第一遍：用 lsof 精确匹配（rollout 文件直接打开的进程）
        var pidToRollout: [Int32: (path: String, sid: String)] = [:]
        for pid in cliAgentPids {
            let directRollouts = findActiveCodexRollouts(pids: [pid])
            if let path = directRollouts.first {
                let filename = (path as NSString).lastPathComponent
                if let range = filename.range(of: #"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"#, options: .regularExpression) {
                    let sid = String(filename[range])
                    if !usedSessionIds.contains(sid) {
                        pidToRollout[pid] = (path: path, sid: sid)
                        usedSessionIds.insert(sid)
                    }
                }
            }
        }

        // 第二遍：为剩余进程做 CWD 匹配
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for pid in cliAgentPids {
            var rolloutPath = pidToRollout[pid]?.path
            var sessionId = pidToRollout[pid]?.sid
            var cwd: String?

            let pidCwd = getProcessCWD(pid: pid)
            let parentCwd: String? = getParentPid(of: pid).flatMap { getProcessCWD(pid: $0) }
            cwd = [pidCwd, parentCwd].compactMap { $0 }.first { $0 != home } ?? pidCwd

            if rolloutPath == nil {
                // Only try CWD matching if we have a specific project directory (not home)
                let hasMeaningfulCwd = (cwd != nil && cwd != home) || (pidCwd != nil && pidCwd != home) || (parentCwd != nil && parentCwd != home)
                if hasMeaningfulCwd {
                    for thread in threads where !usedSessionIds.contains(thread.id) && thread.source != "vscode" {
                        if thread.cwd == cwd || thread.cwd == pidCwd || thread.cwd == parentCwd {
                            if FileManager.default.fileExists(atPath: thread.rolloutPath) {
                                rolloutPath = thread.rolloutPath
                                sessionId = thread.id
                                cwd = cwd ?? thread.cwd
                                usedSessionIds.insert(thread.id)
                                break
                            }
                        }
                    }
                }
            }

            // 解析状态
            let state: SessionState
            let displayName: String
            if let path = rolloutPath {
                state = parseCodexState(from: path)
                let meta = readCodexSessionMeta(path: path)
                cwd = cwd ?? meta.cwd
                if let sid = sessionId,
                   let thread = threads.first(where: { $0.id == sid }) {
                    displayName = cleanCodexThreadName(thread.title)
                } else {
                    displayName = cwd.flatMap { ($0 as NSString).lastPathComponent } ?? "Codex"
                }
            } else {
                state = SessionState(status: .idle)
                displayName = cwd.flatMap { ($0 as NSString).lastPathComponent } ?? "Codex"
            }

            sessions.append(AgentSession(
                id: sessionId ?? "codex-\(pid)",
                agentType: .codex,
                pid: pid,
                taskName: displayName,
                subtitle: state.subtitle,
                status: state.status,
                terminalApp: detectTerminalForProcess(pid: pid),
                workingDirectory: cwd,
                startDate: nil,
                lastUserMessage: state.lastUserMessage,
                lastAssistantMessage: state.lastAssistantMessage,
                completionMarker: state.completionMarker,
                usageInfo: state.usageInfo
            ))
        }

        return sessions
    }

    struct CodexThread {
        let id: String
        let rolloutPath: String
        let cwd: String
        let title: String
        let source: String
        let createdAt: Date?
        let updatedAt: Date?
    }

    /// Codex Desktop's app-server process is long-lived, and the UI only
    /// surfaces the newest desktop thread from sqlite. Keep that newest
    /// thread visible whenever its parsed state is active, finished, or
    /// error so the card stays on screen until a newer desktop thread
    /// replaces it. Startup grace only matters for stale idle states
    /// during app relaunch.
    static func shouldShowDesktopCodexThread(
        state: SessionState,
        threadUpdatedAt: Date?,
        now: Date = Date(),
        monitorStartedAt: Date
    ) -> Bool {
        if state.status == .running ||
            state.status == .waiting ||
            state.status.isRecentlyFinished ||
            state.status == .error {
            return true
        }
        guard let updatedAt = threadUpdatedAt else { return false }
        let secondsSinceUpdate = now.timeIntervalSince(updatedAt)
        let withinStartupGrace = now.timeIntervalSince(monitorStartedAt) <= codexDesktopStartupVisibilityGrace
        let threadRecentlyUpdated = secondsSinceUpdate <= codexDesktopRecentThreadWindow
        return withinStartupGrace && threadRecentlyUpdated
    }

    private func shouldShowDesktopCodexThread(thread: CodexThread, state: SessionState, now: Date = Date()) -> Bool {
        Self.shouldShowDesktopCodexThread(
            state: state,
            threadUpdatedAt: thread.updatedAt,
            now: now,
            monitorStartedAt: monitorStartedAt
        )
    }

    private func readCodexThreads(dbPath: String) -> [CodexThread] {
        // 用 JSON 输出避免 title 含 | 导致字段错位
        let task = Process()
        task.launchPath = "/usr/bin/sqlite3"
        task.arguments = ["-json", dbPath, "SELECT id, rollout_path, cwd, title, source, created_at, updated_at FROM threads WHERE archived=0 ORDER BY updated_at DESC LIMIT 10;"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()

            guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }

            return rows.compactMap { row -> CodexThread? in
                guard let id = row["id"] as? String,
                      let rolloutPath = row["rollout_path"] as? String,
                      let cwd = row["cwd"] as? String,
                      let title = row["title"] as? String,
                      let source = row["source"] as? String else { return nil }
                let createdAt: Date? = {
                    if let ts = row["created_at"] as? TimeInterval {
                        return Date(timeIntervalSince1970: ts)
                    }
                    return nil
                }()
                let updatedAt: Date? = {
                    if let ts = row["updated_at"] as? TimeInterval {
                        return Date(timeIntervalSince1970: ts)
                    }
                    return nil
                }()
                return CodexThread(
                    id: id, rolloutPath: rolloutPath, cwd: cwd,
                    title: title, source: source, createdAt: createdAt, updatedAt: updatedAt
                )
            }
        } catch { return [] }
    }

    private func findCodexRolloutFile(sessionId: String) -> String? {
        // Search the sessions directory for a rollout file matching this session ID
        let sessionsDir = codexDir.appendingPathComponent("sessions")
        let fm = FileManager.default

        // Try recent year/month/day directories (most recent first)
        guard let years = try? fm.contentsOfDirectory(atPath: sessionsDir.path) else { return nil }
        for year in years.sorted().reversed() {
            let yearDir = sessionsDir.appendingPathComponent(year)
            guard let months = try? fm.contentsOfDirectory(atPath: yearDir.path) else { continue }
            for month in months.sorted().reversed() {
                let monthDir = yearDir.appendingPathComponent(month)
                guard let days = try? fm.contentsOfDirectory(atPath: monthDir.path) else { continue }
                for day in days.sorted().reversed() {
                    let dayDir = monthDir.appendingPathComponent(day)
                    guard let files = try? fm.contentsOfDirectory(atPath: dayDir.path) else { continue }
                    for file in files where file.contains(sessionId) && file.hasSuffix(".jsonl") {
                        return dayDir.appendingPathComponent(file).path
                    }
                }
            }
        }
        return nil
    }

    struct CodexMeta {
        var cwd: String?
        var startDate: Date?
        var source: String?
    }

    private func readCodexSessionMeta(path: String) -> CodexMeta {
        guard let handle = FileHandle(forReadingAtPath: path) else { return CodexMeta() }
        defer { handle.closeFile() }

        // Read first 4KB to find session_meta
        let data = handle.readData(ofLength: 4096)
        guard let text = String(data: data, encoding: .utf8) else { return CodexMeta() }

        let firstLine = text.components(separatedBy: "\n").first ?? ""
        guard let lineData = firstLine.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              json["type"] as? String == "session_meta",
              let payload = json["payload"] as? [String: Any] else { return CodexMeta() }

        let cwd = payload["cwd"] as? String
        let source = payload["source"] as? String
        var startDate: Date?
        if let ts = payload["timestamp"] as? String {
            startDate = AgentManager.iso8601Formatter.date(from: ts)
        }

        return CodexMeta(cwd: cwd, startDate: startDate, source: source)
    }

    func parseCodexState(from path: String) -> SessionState {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return SessionState(status: .running)
        }
        defer { handle.closeFile() }

        let fileSize = handle.seekToEndOfFile()
        let readSize: UInt64 = min(fileSize, 131072)  // 128KB to handle long sessions
        handle.seek(toFileOffset: fileSize - readSize)
        let tailData = handle.readDataToEndOfFile()

        guard let tail = String(data: tailData, encoding: .utf8) else {
            return SessionState(status: .running)
        }

        let lines = tail.components(separatedBy: "\n").filter { !$0.isEmpty }

        var lastEventType: String?
        var lastAgentMessage: String?
        var lastUserMessage: String?
        var lastToolCall: String?
        var lastToolCallArgs: [String: Any]?
        var pendingApprovalCmd: String?
        var pendingApprovalJustification: String?
        var hasToolOutput = false
        var hasResponseItems = false
        var hasUserMessageAfterComplete = false
        var foundTaskComplete = false
        var lastTurnAbortReason: String?
        var lastTaskCompleteMarker: String?
        var usageInfo: UsageInfo?

        func decided(status: AgentStatus, subtitle: String? = nil, reason: String, askQuestion: String? = nil, askOptions: [(label: String, description: String)]? = nil, completionMarker: String? = nil) -> SessionState {
            traceParserDecision(
                parser: "codex",
                source: (path as NSString).lastPathComponent,
                status: status,
                subtitle: subtitle,
                reason: reason
            )
            return SessionState(
                status: status,
                subtitle: subtitle,
                askQuestion: askQuestion,
                askOptions: askOptions,
                lastUserMessage: lastUserMessage,
                lastAssistantMessage: lastAgentMessage,
                completionMarker: completionMarker,
                usageInfo: usageInfo
            )
        }

        // Parse from the end to find the most recent state
        for line in lines.reversed() {
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = json["type"] as? String,
                  let payload = json["payload"] as? [String: Any] else { continue }

            if type == "event_msg" {
                let payloadType = payload["type"] as? String
                if payloadType == "task_complete" {
                    if lastEventType == nil { lastEventType = "task_complete" }
                    foundTaskComplete = true
                    if lastTaskCompleteMarker == nil {
                        lastTaskCompleteMarker = (json["timestamp"] as? String)
                            ?? payload["turn_id"] as? String
                            ?? payload["last_agent_message"] as? String
                    }
                    if let msg = payload["last_agent_message"] as? String, lastAgentMessage == nil {
                        lastAgentMessage = String(msg.prefix(80))
                    }
                } else if payloadType == "turn_aborted" {
                    if lastEventType == nil { lastEventType = "turn_aborted" }
                    if lastTurnAbortReason == nil {
                        lastTurnAbortReason = payload["reason"] as? String
                    }
                } else if payloadType == "task_started" {
                    if lastEventType == nil { lastEventType = "task_started" }
                } else if payloadType == "token_count" {
                    // Codex writes one token_count event per model call.
                    // Walking in reverse, the FIRST one we see is the most
                    // recent — capture and don't overwrite.
                    if usageInfo == nil,
                       let info = payload["info"] as? [String: Any] {
                        var u = UsageInfo()
                        if let totals = info["total_token_usage"] as? [String: Any] {
                            u.totalTokens = totals["total_tokens"] as? Int
                            u.cachedInputTokens = totals["cached_input_tokens"] as? Int
                        }
                        if let last = info["last_token_usage"] as? [String: Any] {
                            u.lastInputTokens = last["input_tokens"] as? Int
                        }
                        u.contextWindow = info["model_context_window"] as? Int

                        if let limits = payload["rate_limits"] as? [String: Any] {
                            u.planType = limits["plan_type"] as? String
                            if let primary = limits["primary"] as? [String: Any] {
                                u.primaryPercentUsed = primary["used_percent"] as? Double
                                u.primaryWindowMinutes = primary["window_minutes"] as? Int
                                if let resets = primary["resets_at"] as? Double {
                                    u.primaryResetsAt = Date(timeIntervalSince1970: resets)
                                } else if let resets = primary["resets_at"] as? Int {
                                    u.primaryResetsAt = Date(timeIntervalSince1970: TimeInterval(resets))
                                }
                            }
                            if let secondary = limits["secondary"] as? [String: Any] {
                                u.secondaryPercentUsed = secondary["used_percent"] as? Double
                                u.secondaryWindowMinutes = secondary["window_minutes"] as? Int
                                if let resets = secondary["resets_at"] as? Double {
                                    u.secondaryResetsAt = Date(timeIntervalSince1970: resets)
                                } else if let resets = secondary["resets_at"] as? Int {
                                    u.secondaryResetsAt = Date(timeIntervalSince1970: TimeInterval(resets))
                                }
                            }
                        }
                        usageInfo = u
                    }
                } else if payloadType == "user_message" || payloadType == "agent_message" {
                    let msg = payload["message"] as? String
                    if payloadType == "user_message" {
                        if lastUserMessage == nil {
                            // Match Claude parser format: prefix with "You: "
                            // so the row's middle line reads consistently
                            // across both agent types.
                            lastUserMessage = msg.map { "You: \(String($0.prefix(80)))" }
                        }
                        // user_message AFTER task_complete means new task started
                        if !foundTaskComplete {
                            hasUserMessageAfterComplete = true
                        }
                    } else if payloadType == "agent_message" && lastAgentMessage == nil {
                        lastAgentMessage = msg.map { String($0.prefix(80)) }
                    }
                }
            } else if type == "response_item" {
                hasResponseItems = true
                let itemType = payload["type"] as? String
                if itemType == "function_call_output" {
                    // Walking in reverse: if we see a function_call_output
                    // before the corresponding function_call, it means the
                    // tool has already completed (user answered). Track this
                    // so we don't report request_user_input as still waiting.
                    hasToolOutput = true
                } else if itemType == "function_call" {
                    if lastToolCall == nil {
                        let name = payload["name"] as? String ?? "tool"
                        lastToolCall = name

                        if !hasToolOutput,
                           let argsStr = payload["arguments"] as? String,
                           let argsData = argsStr.data(using: .utf8),
                           let argsDict = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any] {
                            // request_user_input: Codex Plan mode question
                            // (same questions/options shape as Claude AskUserQuestion)
                            if name == "request_user_input" {
                                lastToolCallArgs = argsDict
                            }
                            // exec_command with require_escalated: Codex is
                            // waiting for user approval to run a command.
                            if name == "exec_command",
                               let perms = argsDict["sandbox_permissions"] as? String,
                               perms == "require_escalated" {
                                pendingApprovalCmd = argsDict["cmd"] as? String
                                pendingApprovalJustification = argsDict["justification"] as? String
                            }
                        }
                    }
                }
            }

            // Stop once we have enough context
            if lastEventType != nil && lastAgentMessage != nil && lastUserMessage != nil { break }
        }

        let status: AgentStatus
        let subtitle: String?

        // Detect Codex request_user_input (Plan mode ask) — same as
        // Claude Code AskUserQuestion but delivered via rollout JSONL
        // instead of hooks. Show the question in the UI as .waiting.
        // lastToolCallArgs is only set when the function_call has no
        // matching function_call_output yet (i.e. still unanswered).
        let notFinished = lastEventType != "task_complete" && lastEventType != "turn_aborted"
        let isRequestUserInput = lastToolCallArgs != nil && notFinished
        // Detect Codex exec_command awaiting approval (require_escalated).
        let isPendingApproval = pendingApprovalCmd != nil && notFinished

        // If user sent a message after the last task_complete, a new task is active
        if lastEventType == "task_complete" && hasUserMessageAfterComplete {
            if let tool = lastToolCall {
                status = .running
                subtitle = tool
            } else {
                status = .running
                subtitle = "Thinking..."
            }
        } else if isRequestUserInput {
            status = .waiting
            let question = extractQuestion(from: lastToolCallArgs)
            subtitle = question ?? "Waiting for answer..."
        } else if isPendingApproval {
            status = .waiting
            subtitle = pendingApprovalJustification ?? pendingApprovalCmd ?? "Awaiting approval..."
        } else {
            switch lastEventType {
            case "task_complete":
                status = .justFinished
                subtitle = nil
            case "turn_aborted":
                if lastTurnAbortReason == "interrupted" {
                    status = .idle
                    subtitle = nil
                } else {
                    status = .error
                    subtitle = "Aborted"
                }
            case "task_started":
                if let tool = lastToolCall {
                    status = .running
                    subtitle = tool
                } else {
                    status = .running
                    subtitle = "Thinking..."
                }
            default:
                // No task event found — check if there's active work
                if hasResponseItems {
                    // Has response items = actively working (task_started might be outside tail)
                    status = .running
                    subtitle = lastToolCall ?? "Thinking..."
                } else {
                    status = .idle
                    subtitle = nil
                }
            }
        }

        let askQuestion: String? = isRequestUserInput ? extractQuestion(from: lastToolCallArgs) : nil
        let askOptions: [(label: String, description: String)]? = isRequestUserInput ? extractOptions(from: lastToolCallArgs) : nil

        let reason: String = {
            if isRequestUserInput { return "codex request_user_input" }
            if isPendingApproval { return "codex exec_command require_escalated" }
            switch lastEventType {
            case "task_complete":
                return "event task_complete"
            case "turn_aborted":
                return "event turn_aborted reason=\(lastTurnAbortReason ?? "unknown")"
            case "task_started":
                return "event task_started"
            default:
                if hasResponseItems {
                    return "response_item fallback"
                }
                return "idle fallback without recent task events"
            }
        }()

        return decided(status: status, subtitle: subtitle, reason: reason, askQuestion: askQuestion, askOptions: askOptions, completionMarker: lastTaskCompleteMarker)
    }

    private func cleanCodexThreadName(_ name: String) -> String {
        // Thread names can contain junk like '}]}]}' from truncation
        var cleaned = name
        // Remove trailing JSON-like artifacts
        if let range = cleaned.range(of: #"[}\]]{2,}"#, options: .regularExpression) {
            cleaned = String(cleaned[..<range.lowerBound])
        }
        return String(cleaned.prefix(50)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func findActiveCodexRollouts(pids: [Int32]) -> [String] {
        guard !pids.isEmpty else { return [] }
        let pidArgs = pids.map { String($0) }.joined(separator: ",")
        let task = Process()
        task.launchPath = "/usr/sbin/lsof"
        task.arguments = ["-p", pidArgs, "-Fn"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard let output = String(data: data, encoding: .utf8) else { return [] }
            var paths: [String] = []
            for line in output.components(separatedBy: "\n") {
                if line.hasPrefix("n") && line.contains("rollout-") && line.hasSuffix(".jsonl") {
                    let path = String(line.dropFirst())
                    if !paths.contains(path) { paths.append(path) }
                }
            }
            return paths
        } catch { return [] }
    }

    private func getProcessArgs(pid: Int32) -> String {
        let task = Process()
        task.launchPath = "/bin/ps"
        task.arguments = ["-p", String(pid), "-o", "args="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        } catch { return "" }
    }

    /// After `/clear`, Claude Code starts a new conversation with a fresh
    /// JSONL but the session file still points to the old sessionId. Find
    /// the newest JSONL in the matching project directory so hook events
    /// (which use the new ID) can be matched to the session.
    /// Which conversation this process last reported through a hook.
    ///
    /// Pure so it can be tested without a filesystem or a running CLI.
    /// Returns nil when this process never reported one — the caller then
    /// keeps the id from the session file, which is correct at process start.
    static func conversationForPid(
        _ pid: Int32,
        owners: [String: ConversationOwner]
    ) -> String? {
        owners
            .filter { $0.value.pid == pid }
            .max(by: { $0.value.lastSeen < $1.value.lastSeen })?
            .key
    }

    private func getProcessCWD(pid: Int32) -> String? {
        let task = Process()
        task.launchPath = "/usr/sbin/lsof"
        task.arguments = ["-a", "-p", String(pid), "-d", "cwd", "-Fn"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard let output = String(data: data, encoding: .utf8) else { return nil }
            for line in output.components(separatedBy: "\n") {
                if line.hasPrefix("n/") {
                    return String(line.dropFirst()) // Remove 'n' prefix
                }
            }
        } catch {}
        return nil
    }

    // MARK: - Helpers

    static func isProcessRunning(pid: Int32) -> Bool {
        kill(pid, 0) == 0
    }

    // MARK: - Conversation ownership

    private static var conversationOwnersURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".coder-island/cache/conversation-owners.json")
    }

    /// Entries outlive their process on purpose: the question they answer is
    /// "which conversation did this pid report", and that stays true after the
    /// process dies. A recycled pid can make a stranger look like the owner,
    /// which fails safe — the row keeps its own id instead of borrowing one.
    private static func loadConversationOwners() -> [String: ConversationOwner] {
        guard let data = try? Data(contentsOf: conversationOwnersURL),
              let stored = try? JSONDecoder().decode([String: ConversationOwner].self, from: data) else {
            return [:]
        }
        return stored
    }

    /// One entry per conversation, written once. Bounded so the cache cannot
    /// grow forever; starting over only costs one round of the old guessing.
    private static let conversationOwnersLimit = 2000

    private func conversationOwnersSnapshot() -> [String: ConversationOwner] {
        conversationOwnersLock.lock()
        defer { conversationOwnersLock.unlock() }
        return conversationOwners
    }

    private func recordConversationOwner(conversationId: String, pid: Int32) {
        let now = Date().timeIntervalSince1970
        var snapshot: [String: ConversationOwner]?
        conversationOwnersLock.lock()
        if conversationOwners[conversationId]?.pid != pid {
            conversationOwners[conversationId] = ConversationOwner(pid: pid, lastSeen: now)
            if conversationOwners.count > AgentManager.conversationOwnersLimit {
                conversationOwners = conversationOwners.filter { $0.key == conversationId }
            }
            snapshot = conversationOwners
        }
        conversationOwnersLock.unlock()
        // Encode and write outside the lock: the disk write must not block
        // scan reads.
        guard let snapshot,
              let data = try? JSONEncoder().encode(snapshot) else { return }
        let url = AgentManager.conversationOwnersURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: url, options: .atomic)
    }

    private func findProcesses(named names: [String]) -> [Int32] {
        let task = Process()
        task.launchPath = "/bin/ps"
        task.arguments = ["-axo", "pid,comm"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard let output = String(data: data, encoding: .utf8) else { return [] }

            return output.components(separatedBy: "\n").compactMap { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let parts = trimmed.split(separator: " ", maxSplits: 1)
                guard parts.count == 2 else { return nil }
                let comm = String(parts[1])
                for name in names {
                    let isMatch = comm.hasSuffix("/\(name)") || comm == name
                    let isEmbedded = comm.contains(".cursor/") || comm.contains(".vscode/") || comm.contains("extensions/")
                    if isMatch && !isEmbedded {
                        return Int32(parts[0])
                    }
                }
                return nil
            }
        } catch {
            return []
        }
    }

    private func getParentPid(of pid: Int32) -> Int32? {
        let task = Process()
        task.launchPath = "/bin/ps"
        task.arguments = ["-p", String(pid), "-o", "ppid="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            if let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let ppid = Int32(output), ppid > 1 {
                return ppid
            }
        } catch {}
        return nil
    }

    private func detectTerminalForProcess(pid: Int32) -> String {
        // Display names for terminal apps
        let terminalApps = ["iTerm2", "Terminal", "Ghostty", "Warp", "Alacritty", "kitty", "Cursor", "Codex"]
        // Extra keywords for comm name matching (e.g. iTermServer → iTerm2, Code Helper → VS Code)
        let terminalAliases: [String: String] = [
            "iterm": "iTerm2",
            "code helper": "VS Code",
            "visual studio code": "VS Code",
        ]
        /// Non-terminal hosts that embed a shell (Claude for Desktop, etc.).
        /// Detected by bundle identifier so we don't false-match on the
        /// Claude agent label or on unrelated apps named "Claude".
        let hostByBundleId: [String: String] = [
            "com.anthropic.claudefordesktop": "Claude App",
        ]
        let workspace = NSWorkspace.shared

        let matchAppName: (String) -> String? = { name in
            if terminalApps.contains(name) { return name }
            let lower = name.lowercased()
            for (alias, display) in terminalAliases {
                if lower.contains(alias) { return display }
            }
            return nil
        }

        /// Look up a running app by its PID and return either a terminal
        /// match, a host-by-bundle-id match, or nil.
        let matchRunningApp: (Int32) -> String? = { appPid in
            guard let app = workspace.runningApplications.first(where: { $0.processIdentifier == appPid }) else {
                return nil
            }
            if let bundleId = app.bundleIdentifier, let host = hostByBundleId[bundleId] {
                return host
            }
            if let name = app.localizedName, let matched = matchAppName(name) {
                return matched
            }
            return nil
        }

        // First, check if the process itself is a known terminal/host
        if let matched = matchRunningApp(pid) {
            return matched
        }

        // Strategy 1: Walk up the process tree (works when terminal PID is a direct ancestor)
        var currentPid = pid
        var visited: Set<Int32> = [pid]
        let maxDepth = 10

        for _ in 0..<maxDepth {
            guard let ppid = getParentPid(of: currentPid) else { break }
            if visited.contains(ppid) { break }
            visited.insert(ppid)

            if let matched = matchRunningApp(ppid) {
                return matched
            }

            let task = Process()
            task.launchPath = "/bin/ps"
            task.arguments = ["-p", String(ppid), "-o", "comm="]
            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            if let _ = try? task.run() {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                if let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) {
                    let commName = output.components(separatedBy: "/").last ?? output
                    let commLower = commName.lowercased()
                    // Check aliases first (e.g. iTermServer → iTerm2) to avoid
                    // "Terminal" falsely matching "iTermServer"
                    for (alias, app) in terminalAliases {
                        if commLower.contains(alias) {
                            return app
                        }
                    }
                    for app in terminalApps {
                        if commLower.contains(app.lowercased()) {
                            return app
                        }
                    }
                }
            }

            currentPid = ppid
        }

        // Strategy 2: TTY-based detection
        // On macOS, terminal apps (Terminal.app, iTerm2, Warp, etc.) are NOT direct
        // ancestors in the process tree. The chain is: TerminalApp → forkpty → login → shell → process,
        // but ppid walks: process → shell → login → launchd, skipping the GUI app.
        // Instead, find the process's TTY and match it against running terminal app children.
        if let tty = getProcessTTY(pid: pid) {
            // Get all PIDs on the same TTY
            let ttyPids = getPidsOnTTY(tty)
            // Check which running terminal app (or embedded host like
            // Claude App) owns any process on this TTY.
            for app in workspace.runningApplications {
                let hostLabel: String? = {
                    if let bundleId = app.bundleIdentifier, let host = hostByBundleId[bundleId] {
                        return host
                    }
                    if let name = app.localizedName, terminalApps.contains(name) {
                        return name
                    }
                    return nil
                }()
                guard let label = hostLabel else { continue }
                let appPid = app.processIdentifier
                if ttyPids.contains(appPid) {
                    return label
                }
                // Check if any process on this TTY has this app as an ancestor
                for ttyPid in ttyPids {
                    if isAncestor(appPid, of: ttyPid) {
                        return label
                    }
                }
            }
        }

        return "Terminal"
    }

    private func getProcessTTY(pid: Int32) -> String? {
        let task = Process()
        task.launchPath = "/bin/ps"
        task.arguments = ["-p", String(pid), "-o", "tty="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            if let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !output.isEmpty, output != "??" {
                return output
            }
        } catch {}
        return nil
    }

    private func getPidsOnTTY(_ tty: String) -> Set<Int32> {
        let task = Process()
        task.launchPath = "/bin/ps"
        task.arguments = ["-t", tty, "-o", "pid="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard let output = String(data: data, encoding: .utf8) else { return [] }
            let pids = output.components(separatedBy: "\n").compactMap { line -> Int32? in
                Int32(line.trimmingCharacters(in: .whitespaces))
            }
            return Set(pids)
        } catch {
            return []
        }
    }

    private func isAncestor(_ ancestorPid: Int32, of pid: Int32) -> Bool {
        var current = pid
        var visited: Set<Int32> = [pid]
        for _ in 0..<15 {
            guard let ppid = getParentPid(of: current) else { return false }
            if ppid == ancestorPid { return true }
            if visited.contains(ppid) { return false }
            visited.insert(ppid)
            current = ppid
        }
        return false
    }
}

/// One `<pid>.json` from `~/.codebuddy/sessions/`.
/// Which agent process reported a conversation, and when.
///
/// Recorded from hook events (`$PPID`), which are the only place a conversation
/// is tied to a process: a Claude session file keeps the id from process start
/// and is never rewritten by `/clear`.
struct ConversationOwner: Codable {
    let pid: Int32
    var lastSeen: Double
}

struct CodeBuddySessionRecord: Equatable {
    let pid: Int32
    let sessionId: String
    let cwd: String
    /// Milliseconds since epoch, as CodeBuddy writes it. 0 when absent.
    let startedAt: Double
}

// MARK: - Trae CN snapshot polling

/// One Trae session as seen through its snapshot git tags. Trae exposes no
/// usable hook channel (ADR 0004), so one tag per chat turn is the only
/// lifecycle signal it gives us.
struct TraeSnapshot {
    let sessionId: String
    /// A turn has a `before-chat-turn` tag but no matching `after-`.
    let running: Bool
    let finishedTurnId: String?
    let finishedAt: Date?
    /// Newest tag mtime in this session — used to age out sessions that were
    /// left stuck in `running` by a Trae crash or a machine sleep.
    let lastActivityAt: Date?
    let workspace: String?
}

enum TraeSnapshotReader {
    static let moduleRoot = NSHomeDirectory()
        + "/Library/Application Support/Trae CN/ModularData/ai-agent"
    static let beforePrefix = "before-chat-turn-"
    static let afterPrefix = "after-chat-turn-"

    static func readAll() -> [TraeSnapshot] {
        let fm = FileManager.default
        let snapshotRoot = moduleRoot + "/snapshot"
        guard let ids = try? fm.contentsOfDirectory(atPath: snapshotRoot) else { return [] }

        let projectIds = projectIdMap()
        var result: [TraeSnapshot] = []
        result.reserveCapacity(ids.count)

        for sessionId in ids {
            let tagsPath = snapshotRoot + "/" + sessionId + "/v2/.git/refs/tags"
            guard let files = try? fm.contentsOfDirectory(atPath: tagsPath) else { continue }

            var started: [String: Date] = [:]
            var finished: [String: Date] = [:]
            for file in files {
                let path = tagsPath + "/" + file
                if file.hasPrefix(beforePrefix) {
                    let turnId = String(file.dropFirst(beforePrefix.count))
                    let attrs = try? fm.attributesOfItem(atPath: path)
                    started[turnId] = (attrs?[.modificationDate] as? Date) ?? .distantPast
                } else if file.hasPrefix(afterPrefix) {
                    let turnId = String(file.dropFirst(afterPrefix.count))
                    let attrs = try? fm.attributesOfItem(atPath: path)
                    finished[turnId] = (attrs?[.modificationDate] as? Date) ?? .distantPast
                }
            }

            let running = started.keys.contains { finished[$0] == nil }
            let latest = finished.max { $0.value < $1.value }
            let lastActivity = (Array(started.values) + Array(finished.values)).max()
            result.append(TraeSnapshot(
                sessionId: sessionId,
                running: running,
                finishedTurnId: latest?.key,
                finishedAt: latest?.value,
                lastActivityAt: lastActivity,
                workspace: workspacePath(sessionId: sessionId, projectIds: projectIds)
            ))
        }
        return result
    }

    /// Trae keeps the sandbox grant under the *project* id, not the session id.
    /// The only place that links the two is the renderer's Handoff log line:
    ///   [Handoff] stage=entry_state_evaluated payload={"sessionId":…,"sessionLocalProjectId":…}
    /// Only the newest log directory is read — older runs belong to sessions
    /// the watcher has already aged out.
    static func projectIdMap(tailBytes: Int = 262_144) -> [String: String] {
        let logsRoot = NSHomeDirectory() + "/Library/Application Support/Trae CN/logs"
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: logsRoot),
              let newest = dirs.filter({ $0.hasPrefix("20") }).max() else { return [:] }
        let logPath = logsRoot + "/" + newest + "/window1/renderer.log"
        guard let handle = FileHandle(forReadingAtPath: logPath) else { return [:] }
        defer { try? handle.close() }

        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd() else { return [:] }
        let text = String(decoding: data, as: UTF8.self)

        var map: [String: String] = [:]
        for line in text.split(separator: "\n") where line.contains("entry_state_evaluated") {
            guard let marker = line.range(of: "payload=") else { continue }
            let jsonPart = String(line[marker.upperBound...])
            guard let object = try? JSONSerialization.jsonObject(with: Data(jsonPart.utf8)) as? [String: Any],
                  let sessionId = object["sessionId"] as? String,
                  let projectId = object["sessionLocalProjectId"] as? String,
                  !projectId.isEmpty else { continue }
            map[sessionId] = projectId
        }
        return map
    }

    /// Walks session id → project id → sandbox grant. Falls back to the session
    /// id itself, which covers the case where Trae wrote the grant under it.
    static func workspacePath(sessionId: String, projectIds: [String: String]) -> String? {
        var candidates = [sessionId]
        if let projectId = projectIds[sessionId] { candidates.insert(projectId, at: 0) }
        for candidate in candidates {
            if let workspace = workspaceFromSandbox(candidate) { return workspace }
        }
        return nil
    }

    /// Trae records which workspaces it granted the sandbox access to. Absent
    /// when a session never touched the sandbox — callers must degrade rather
    /// than drop the notification.
    static func workspaceFromSandbox(_ projectId: String) -> String? {
        let path = moduleRoot + "/sandbox/" + projectId + ".json"
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let permissions = object["permission"] as? [[String: Any]] else { return nil }
        for permission in permissions where permission["dir_type"] as? String == "workspace" {
            if let workspace = permission["file_inherit_user"] as? String { return workspace }
        }
        return nil
    }
}
