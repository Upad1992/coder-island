import Foundation

/// Receives Claude Code hook requests via a Unix-domain socket and
/// waits for UI responses before replying. The transport is implemented
/// by HookServerSocket; this class holds the pending-request table and
/// the business logic for permission / ask / event handling.
///
/// Migrated from a localhost:19876 HTTP server in Apr 2026 — see
/// HookInstaller.swift for the matching shell-launcher side.
class HookServer {
    static let shared = HookServer()

    private var socketServer: HookServerSocket?
    private var pendingRequests = [String: PendingRequest]()
    private let queue = DispatchQueue(label: "com.coderisland.hookserver")

    /// Published for UI to observe
    var onPermissionRequest: ((PermissionRequest) -> Void)?
    var onAskQuestion: ((AskRequest) -> Void)?

    /// Resolves the session id a hook reported onto the id this app keys the
    /// session by. Set by `AppDelegate`; `nil` means "take it as reported",
    /// which is the pre-/clear behaviour.
    var canonicalSessionId: ((String, Int32?) -> String)?

    /// Invoked when a pending request is dropped by the expiry sweeper.
    /// Without this the connection is closed but the banner stays on
    /// screen, and every button on it is a no-op because the entry is
    /// already gone. Wired to the same dismissal used when the CLI
    /// resolves a prompt out-of-band.
    var onRequestExpired: ((_ requestId: String) -> Void)?

    /// Invoked when a non-interactive Claude Code event hook fires
    /// (PreToolUse / PostToolUse / PostToolUseFailure / Stop / StopFailure /
    /// UserPromptSubmit). Wired to AgentManager.applyHookEvent by AppDelegate.
    var onLifecycleEvent: ((_ eventName: String,
                            _ sessionId: String,
                            _ agentId: String?,
                            _ toolName: String?,
                            _ toolInput: [String: Any]?,
                            _ errorMessage: String?) -> Void)?

    private init() {}

    func start() {
        let server = HookServerSocket(queue: queue)
        do {
            try server.start { [weak self] action, payload, reply in
                self?.handleRequest(actionLine: action, payloadData: payload, reply: reply)
            }
            socketServer = server
            startExpirySweeper()
            debugLog("[HookServer] Listening on \(HookServerSocket.defaultPath)")
        } catch {
            debugLog("[HookServer] Failed to start: \(error)")
        }
    }

    func stop() {
        socketServer?.stop()
        socketServer = nil
    }

    // MARK: - Request dispatch

    private func handleRequest(actionLine: String, payloadData: Data, reply: @escaping (Data) -> Void) {
        // The launcher passes its $PPID (the agent process) along with the
        // action: "permission 4711". Older launchers send the action alone,
        // in which case hookPid is nil and everything behaves as before.
        let parts = actionLine.split(separator: " ", maxSplits: 1).map(String.init)
        let action = parts.first ?? actionLine
        let hookPid: Int32? = parts.count > 1 ? Int32(parts[1]) : nil
        let body = String(data: payloadData, encoding: .utf8) ?? ""
        debugLog("[HookServer] action=\(action) hookPid=\(hookPid.map(String.init) ?? "nil") bodyLen=\(body.count)")
        guard let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] else {
            debugLog("[HookServer] JSON parse failed, body: \(body.prefix(200))")
            reply(Data("{}".utf8))
            return
        }

        let requestId = UUID().uuidString
        let reportedSessionId = json["session_id"] as? String ?? json["sessionId"] as? String ?? "unknown"
        // The hook reports the conversation id; after /clear that is no longer
        // the id the session row uses. Let the owner resolve it (by id, then by
        // the reporting process' pid) so the card lands on the right row.
        let sessionId = canonicalSessionId?(reportedSessionId, hookPid) ?? reportedSessionId

        // CodeBuddy gets its own launcher script so the reply can be framed
        // per platform (its `message` replaces the whole denial reason, while
        // Claude appends to a standard one). Everything else about the request
        // is byte-identical, so both actions share this branch.
        let origin: PermissionOrigin = action == "permission-cb" ? .codebuddy : .claude

        // Capability gate. When the platform's "notify" switch is off we answer
        // "no decision" straight away: the agent falls back to its own prompt
        // instead of blocking until TTL. This is deliberately done here rather
        // than by uninstalling hooks — toggling stays instant and touches no
        // platform config file.
        let carriesDecision = action == "permission" || action == "permission-cb" || action == "ask"
        if carriesDecision,
           !AgentCapabilitySettings.isEnabled(.notify, for: origin.agentType) {
            debugLog("[HookServer] notify disabled for \(origin.agentType.rawValue), replying no decision")
            reply(Data("{}".utf8))
            return
        }

        switch action {
        case "permission", "permission-cb":
            // Dump full payload once so we can see what fields Claude Code actually sends.
            HookServer.dumpPayload(path: "/permission", body: body)

            // Claude Code hooks emit snake_case (tool_name/tool_input); accept camelCase too.
            let toolName = (json["tool_name"] as? String)
                ?? (json["toolName"] as? String)
                ?? "Unknown"
            // Unified ingress log so the e2e test can verify permission
            // requests landed alongside PreToolUse / PostToolUse events.
            HookServer.traceEventIngress(
                eventName: "PermissionRequest",
                sessionId: sessionId,
                agentId: nil,
                toolName: toolName,
                pid: hookPid
            )
            let toolInput = (json["tool_input"] as? [String: Any])
                ?? (json["toolInput"] as? [String: Any])
                ?? [:]
            let inputDesc = describeToolInput(tool: toolName, input: toolInput)
            let cwd = json["cwd"] as? String ?? ""

            // Parse permission_suggestions — the agent tells us exactly which
            // rule "allow and don't ask again" should persist. The two
            // platforms use different shapes; see `parseAllowSuggestion`.
            let allowSuggestion = HookServer.parseAllowSuggestion(from: json)

            let request = PermissionRequest(
                id: requestId,
                sessionId: sessionId,
                toolName: toolName,
                description: inputDesc,
                toolInput: toolInput,
                cwd: cwd,
                allowSuggestion: allowSuggestion,
                origin: origin
            )

            pendingRequests[requestId] = PendingRequest(
                reply: reply,
                type: .permission,
                allowSuggestion: allowSuggestion,
                originalToolInput: nil,
                createdAt: Date(),
                sessionId: sessionId,
                origin: origin
            )

            DispatchQueue.main.async {
                self.onPermissionRequest?(request)
            }

        case "ask":
            // Unified ingress log entry — same as /event and /permission.
            HookServer.traceEventIngress(
                eventName: "AskUserQuestion",
                sessionId: sessionId,
                agentId: nil,
                toolName: "AskUserQuestion",
                pid: hookPid
            )
            let toolInput = json["tool_input"] as? [String: Any] ?? json
            var question = "Question from Claude"
            var header = ""
            var options: [(label: String, description: String)] = []
            var multiSelect = false

            if let questions = toolInput["questions"] as? [[String: Any]],
               let first = questions.first {
                question = first["question"] as? String ?? question
                header = first["header"] as? String ?? ""
                multiSelect = first["multiSelect"] as? Bool ?? false
                if let opts = first["options"] as? [[String: Any]] {
                    options = opts.compactMap { opt in
                        guard let label = opt["label"] as? String else { return nil }
                        return (label: label, description: opt["description"] as? String ?? "")
                    }
                }
            }

            let request = AskRequest(
                id: requestId,
                sessionId: sessionId,
                question: header.isEmpty ? question : "[\(header)] \(question)",
                header: header,
                options: options,
                multiSelect: multiSelect
            )

            pendingRequests[requestId] = PendingRequest(
                reply: reply,
                type: .ask,
                allowSuggestion: nil,
                originalToolInput: toolInput,
                createdAt: Date(),
                sessionId: sessionId,
                origin: .claude
            )
            debugLog("[HookServer] Ask request created: id=\(requestId) q=\(question) opts=\(options.count)")

            DispatchQueue.main.async {
                debugLog("[HookServer] Calling onAskQuestion callback")
                self.onAskQuestion?(request)
            }

        case "event":
            // Generic lifecycle event relay for PreToolUse / PostToolUse /
            // PostToolUseFailure / Stop / StopFailure / UserPromptSubmit.
            // These don't need to wait for a UI decision — respond with an
            // empty hook output immediately so Claude Code is never blocked.
            let eventName = json["hook_event_name"] as? String ?? ""
            let agentId = json["agent_id"] as? String
            let toolName = json["tool_name"] as? String
            let toolInput = json["tool_input"] as? [String: Any]
            let errorMessage = (json["error"] as? String)
                ?? (json["error_details"] as? String)
                ?? (json["last_assistant_message"] as? String)

            // Lightweight ingress log: one line per event to confirm arrival.
            HookServer.traceEventIngress(
                eventName: eventName,
                sessionId: sessionId,
                agentId: agentId,
                toolName: toolName,
                pid: hookPid
            )

            // Respond right away so the shell script / Claude Code unblock.
            reply(Data("{}".utf8))

            let sid = sessionId  // captured
            DispatchQueue.main.async {
                self.onLifecycleEvent?(
                    eventName, sid, agentId, toolName, toolInput, errorMessage
                )
            }

        default:
            debugLog("[HookServer] unknown action=\(action)")
            reply(Data("{}".utf8))
        }
    }

    // MARK: - Respond to pending requests

    /// Respond to a pending permission request with the user's decision.
    /// The body sent back is the *final* hook JSON that the shell script will
    /// echo verbatim to Claude Code — it must conform to Claude's
    /// `hookSpecificOutput.decision` schema for `PermissionRequest`.
    func respondToPermission(
        requestId: String,
        decision: PermissionDecisionKind,
        message: String = ""
    ) {
        queue.async {
            guard let pending = self.pendingRequests.removeValue(forKey: requestId) else { return }
            let body = HookServer.buildPermissionHookOutput(
                decision: decision,
                suggestion: pending.allowSuggestion,
                message: message,
                origin: pending.origin
            )
            pending.reply(Data(body.utf8))
        }
    }

    /// Back-compat shim so older callers still compile.
    func respondToPermission(requestId: String, allow: Bool) {
        respondToPermission(requestId: requestId, decision: allow ? .allow : .deny)
    }

    /// Dismiss a permission request here without deciding: reply "no decision"
    /// so the CLI falls back to its own terminal prompt. This is the card's
    /// corner ×, and it is what makes "jump back and answer there" possible
    /// without first denying.
    func cancelPermission(requestId: String) {
        queue.async {
            guard let pending = self.pendingRequests.removeValue(forKey: requestId) else { return }
            pending.reply(Data("{}".utf8))
        }
    }

    /// Build the exact JSON that a PermissionRequest hook must return to Claude Code.
    /// Schema reference (Claude Code 2.1.x src/types/hooks.ts):
    ///   hookSpecificOutput.hookEventName = "PermissionRequest"
    ///   hookSpecificOutput.decision.behavior = "allow" | "deny"
    ///   (allow) decision.updatedPermissions?: PermissionUpdate[]
    ///   (deny)  decision.message?: string
    static func buildPermissionHookOutput(
        decision: PermissionDecisionKind,
        suggestion: PermissionSuggestion?,
        message: String = "",
        origin: PermissionOrigin = .claude
    ) -> String {
        var decisionObj: [String: Any] = [:]
        switch decision {
        case .allow:
            decisionObj["behavior"] = "allow"
        case .allowAlways:
            decisionObj["behavior"] = "allow"
            if let suggestion = suggestion {
                // Claude Code's permissionUpdateSchema shape: addRules with rules array
                let rules: [[String: String]] = suggestion.rules.map { rule in
                    ["toolName": rule.toolName, "ruleContent": rule.ruleContent]
                }
                let update: [String: Any] = [
                    "type": "addRules",
                    "rules": rules,
                    "behavior": "allow",
                    "destination": suggestion.destination
                ]
                decisionObj["updatedPermissions"] = [update]
            }
        case .deny:
            decisionObj["behavior"] = "deny"
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            // CodeBuddy replaces the whole denial reason with `message` and the
            // host then prefixes `Error: `, so a bare instruction reads as if
            // the tool itself failed. Claude appends our text to a standard
            // "user denied" notice, so it must stay unwrapped.
            switch origin {
            case .claude:
                decisionObj["message"] = text.isEmpty ? "Denied in Coder Island" : text
            case .codebuddy:
                // Phrased as an instruction, not a report: CodeBuddy surfaces
                // this as a tool *error*, and a bare "the user said X" reads as
                // a failure to explain rather than an instruction to follow.
                decisionObj["message"] = text.isEmpty
                    ? "The user denied this tool call. Do not retry it as-is."
                    : "The user denied this tool call. Do not retry it as-is. Instead, do this: \(text)"
            }
        }

        let output: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": decisionObj
            ]
        ]

        if let data = try? JSONSerialization.data(withJSONObject: output, options: []),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    func respondToAsk(requestId: String, answer: String) {
        queue.async {
            guard let pending = self.pendingRequests.removeValue(forKey: requestId) else { return }
            let body = HookServer.buildAskHookOutput(
                originalToolInput: pending.originalToolInput,
                answer: answer
            )
            pending.reply(Data(body.utf8))
        }
    }

    /// User dismissed the question in the notch without answering it.
    /// Answering with a deny is what makes Claude stop waiting and move
    /// on (the same outcome as pressing ESC in its own UI); an empty
    /// object would leave the prompt pending.
    func cancelAsk(requestId: String) {
        queue.async {
            guard let pending = self.pendingRequests.removeValue(forKey: requestId) else { return }
            pending.reply(Data(HookServer.buildAskCancelHookOutput().utf8))
        }
    }

    /// Cancelling from the notch is the equivalent of ESC in the terminal:
    /// the question is dismissed and Claude carries on without an answer.
    /// An empty `{}` would not do that — it means "no decision", so Claude
    /// keeps waiting on its own prompt. A deny is what actually cancels.
    static func buildAskCancelHookOutput() -> String {
        let output: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": [
                    "behavior": "deny",
                    "message": "User cancelled the question in Coder Island and declined to answer. Continue without asking again."
                ]
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: output, options: []),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    /// Build the JSON the AskUserQuestion permission hook returns to
    /// Claude Code. The shape is the same as a regular permission "allow"
    /// response, BUT we ALSO inject `updatedInput` which contains the
    /// original `questions` array plus a new `answers` map keyed by
    /// question text. Claude's AskUserQuestionTool.call() sees a
    /// pre-populated `answers` field and skips its terminal fallback
    /// UI, returning the user's choice directly.
    ///
    /// Reference: Claude Code 2.1.x
    /// src/tools/AskUserQuestionTool/AskUserQuestionTool.tsx — `answers`
    /// field on the input schema, line 56.
    static func buildAskHookOutput(
        originalToolInput: [String: Any]?,
        answer: String
    ) -> String {
        // Extract the questions array. We need it back in updatedInput
        // because Claude Code uses updatedInput as the *complete* new
        // tool input — partial updates would lose the questions.
        let questions = (originalToolInput?["questions"] as? [[String: Any]]) ?? []

        // Build the answers map. We currently only handle the single-
        // question case (which is the only one our UI supports). For
        // multi-question prompts, all answers map to the same value —
        // not great but better than crashing.
        var answersMap: [String: String] = [:]
        for q in questions {
            if let questionText = q["question"] as? String {
                answersMap[questionText] = answer
            }
        }

        var updatedInput: [String: Any] = [:]
        if !questions.isEmpty {
            updatedInput["questions"] = questions
        }
        updatedInput["answers"] = answersMap

        let output: [String: Any] = [
            "hookSpecificOutput": [
                "hookEventName": "PermissionRequest",
                "decision": [
                    "behavior": "allow",
                    "updatedInput": updatedInput
                ]
            ]
        ]

        if let data = try? JSONSerialization.data(withJSONObject: output, options: []),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    // MARK: - Expiry sweeper

    /// Default time a permission/ask request may sit waiting for a UI
    /// response before we drop it and free its connection. The real
    /// value is user-configurable (see `resolvedPendingRequestTTL`);
    /// anything past a couple of minutes feels like a hang, so the
    /// default is deliberately short.
    static let defaultPendingRequestTTL: TimeInterval = 120

    /// Allowed range for the user-facing timeout preference.
    static let pendingRequestTTLRange: ClosedRange<TimeInterval> = 30...300

    /// UserDefaults key backing the timeout preference.
    static let pendingRequestTTLDefaultsKey = "pendingRequestTTLSeconds"

    /// Reads the user preference, falling back to the default and
    /// clamping into the supported range so a hand-edited plist or a
    /// stale value can never disable the safety net.
    static func resolvedPendingRequestTTL(_ defaults: UserDefaults = .standard) -> TimeInterval {
        let stored = defaults.double(forKey: pendingRequestTTLDefaultsKey)
        let value = stored > 0 ? stored : defaultPendingRequestTTL
        return min(max(value, pendingRequestTTLRange.lowerBound), pendingRequestTTLRange.upperBound)
    }

    /// Pure decision used by the sweeper: which request ids are older
    /// than `ttl` as of `now`. Extracted from the timer so it can be
    /// tested without waiting or touching real connections.
    static func expiredRequestIDs(
        createdAt: [String: Date],
        now: Date,
        ttl: TimeInterval
    ) -> [String] {
        let cutoff = now.addingTimeInterval(-ttl)
        return createdAt
            .filter { $0.value < cutoff }
            .map(\.key)
            .sorted()
    }

    private var sweepTimer: DispatchSourceTimer?

    private func startExpirySweeper() {
        guard sweepTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        // Sweep every 10s so the user-visible timeout lands close to
        // the configured value instead of up to a minute late. The
        // sweep is O(n) over a dict that typically holds 0–2 entries.
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self] in
            self?.sweepExpiredRequests()
        }
        timer.resume()
        sweepTimer = timer
    }

    private func sweepExpiredRequests() {
        let ttl = HookServer.resolvedPendingRequestTTL()
        let createdAt = pendingRequests.mapValues { $0.createdAt }
        let expiredIDs = HookServer.expiredRequestIDs(createdAt: createdAt, now: Date(), ttl: ttl)
        guard !expiredIDs.isEmpty else { return }
        for id in expiredIDs {
            guard let pending = pendingRequests.removeValue(forKey: id) else { continue }
            // Best-effort: respond with an empty hook output so Claude
            // Code unblocks (it falls back to its default permission /
            // terminal-ask flow). Then drop the entry.
            pending.reply(Data("{}".utf8))
            // Report the exact request that expired, not its session: one
            // session can hold several pending requests, and dropping all of
            // them here is what used to make queue tabs disappear in pairs.
            DispatchQueue.main.async { [weak self] in
                self?.onRequestExpired?(id)
            }
            debugLog("[HookServer] Swept expired pending request id=\(id) age>\(Int(ttl))s")
        }
    }

    // MARK: - Helpers

    private func describeToolInput(tool: String, input: [String: Any]) -> String {
        switch tool {
        case "Bash":
            if let cmd = input["command"] as? String { return "$ \(cmd)" }
            return "Run command"
        case "Write":
            return "Write \(shortPath(input["file_path"] as? String))"
        case "Edit", "MultiEdit":
            return "Edit \(shortPath(input["file_path"] as? String))"
        case "Read":
            return "Read \(shortPath(input["file_path"] as? String))"
        case "NotebookEdit":
            return "Edit notebook \(shortPath(input["notebook_path"] as? String))"
        case "Glob":
            return "Glob \(input["pattern"] as? String ?? "")"
        case "Grep":
            let pattern = input["pattern"] as? String ?? ""
            let path = input["path"] as? String ?? ""
            return path.isEmpty ? "Grep \"\(pattern)\"" : "Grep \"\(pattern)\" in \(shortPath(path))"
        case "WebFetch":
            if let url = input["url"] as? String {
                let prompt = input["prompt"] as? String ?? ""
                return prompt.isEmpty ? "Fetch \(url)" : "Fetch \(url) — \(prompt)"
            }
            return "Fetch URL"
        case "WebSearch":
            return "Search: \(input["query"] as? String ?? "")"
        case "Task":
            if let desc = input["description"] as? String {
                let prompt = (input["prompt"] as? String) ?? ""
                return prompt.isEmpty ? "Agent: \(desc)" : "Agent: \(desc) — \(prompt)"
            }
            return "Run subagent"
        default:
            // Fallback: show any short scalar fields so we don't just say the tool name
            let scalars = input.compactMap { key, value -> String? in
                if let s = value as? String, !s.isEmpty { return "\(key)=\(s)" }
                return nil
            }
            let joined = scalars.prefix(3).joined(separator: " ")
            return joined.isEmpty ? tool : "\(tool) \(joined)"
        }
    }

    /// Extract the rule that "allow and don't ask again" should persist.
    ///
    /// Claude sends `{type:"addRules", rules:[{toolName, ruleContent}], destination}` —
    /// already the shape we send back. CodeBuddy sends
    /// `{rule:{toolName, ruleContent?}, behavior, destination, label}`: a single
    /// rule object and no `type`, so it has to be mapped into the same
    /// `addRules` shape before it can be returned as `updatedPermissions`.
    /// Both platforms accept `session` as a destination.
    static func parseAllowSuggestion(from json: [String: Any]) -> PermissionSuggestion? {
        guard let suggestions = json["permission_suggestions"] as? [[String: Any]] else { return nil }

        for suggestion in suggestions {
            guard (suggestion["behavior"] as? String) == "allow" else { continue }

            if (suggestion["type"] as? String) == "addRules",
               let rulesRaw = suggestion["rules"] as? [[String: Any]] {
                let rules: [(toolName: String, ruleContent: String)] = rulesRaw.compactMap { r in
                    guard let tn = r["toolName"] as? String else { return nil }
                    return (toolName: tn, ruleContent: r["ruleContent"] as? String ?? "")
                }
                if !rules.isEmpty {
                    return PermissionSuggestion(
                        destination: suggestion["destination"] as? String ?? "localSettings",
                        behavior: "allow",
                        rules: rules
                    )
                }
            }

            if let rule = suggestion["rule"] as? [String: Any],
               let toolName = rule["toolName"] as? String, !toolName.isEmpty {
                return PermissionSuggestion(
                    destination: suggestion["destination"] as? String ?? "session",
                    behavior: "allow",
                    rules: [(toolName: toolName, ruleContent: rule["ruleContent"] as? String ?? "")]
                )
            }
        }
        return nil
    }

    /// Lightweight one-line log of every lifecycle event arriving at /event.
    /// Lets us count Pre/Post/Stop/UserPromptSubmit actually received.
    static func traceEventIngress(
        eventName: String,
        sessionId: String,
        agentId: String?,
        toolName: String?,
        pid: Int32? = nil
    ) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/CoderIsland", isDirectory: true)
            .appendingPathComponent("hook-ingress.log")
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let ts = AgentManager.iso8601TraceFormatter.string(from: Date())
        let sid = String(sessionId.prefix(8))
        let agent = agentId.map { " agent=\($0.prefix(8))" } ?? ""
        let tool = toolName.map { " tool=\($0)" } ?? ""
        let ppid = pid.map { " ppid=\($0)" } ?? ""
        let line = "\(ts) \(eventName) sid=\(sid)\(agent)\(tool)\(ppid)\n"
        guard let data = line.data(using: .utf8),
              let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {}
    }

    /// Append raw hook payloads to ~/Library/Logs/CoderIsland/hook-payloads.log for inspection.
    static func dumpPayload(path: String, body: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/CoderIsland", isDirectory: true)
            .appendingPathComponent("hook-payloads.log")
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let ts = AgentManager.iso8601TraceFormatter.string(from: Date())
        let line = "\(ts) \(path)\n\(body)\n---\n"
        guard let data = line.data(using: .utf8),
              let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {}
    }

    private func shortPath(_ path: String?) -> String {
        guard let path = path, !path.isEmpty else { return "file" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

// MARK: - Data models

struct PermissionRequest: Identifiable {
    let id: String
    let sessionId: String
    let toolName: String
    let description: String
    let toolInput: [String: Any]
    /// The cwd of the Claude Code session — used when writing project-local settings.
    var cwd: String = ""
    /// Suggestions from Claude Code about what "allow and don't ask again" should add.
    var allowSuggestion: PermissionSuggestion? = nil
    /// Which CLI asked. Only changes how a denial is worded.
    var origin: PermissionOrigin = .claude

    /// Name shown on the card so a CodeBuddy prompt doesn't say "Claude".
    var agentDisplayName: String {
        origin == .codebuddy ? "CodeBuddy" : "Claude"
    }

    /// Whether "allow and don't ask again" can actually take effect.
    ///
    /// CodeBuddy 2.167.0's interactive path reads `decision.behavior` only and
    /// returns before touching `updatedPermissions`, so the rule is silently
    /// dropped (measured — see `docs/codebuddy-hooks.md` §9). Offering the
    /// button would promise something the platform doesn't do.
    var canPersistRule: Bool {
        origin != .codebuddy
    }
}

/// Which CLI a permission request came from. The decision schema is identical
/// on both sides — only the wording of the denial reason has to differ, because
/// CodeBuddy replaces its default reason with ours while Claude appends.
enum PermissionOrigin {
    case claude
    case codebuddy

    /// The platform a request came from, so capability switches can be read
    /// without every call site inventing its own mapping.
    var agentType: AgentType {
        switch self {
        case .claude: return .claudeCode
        case .codebuddy: return .codebuddy
        }
    }
}

/// A single persist-rule suggestion from Claude Code's PermissionRequest hook payload.
struct PermissionSuggestion {
    let destination: String  // e.g. "localSettings"
    let behavior: String     // e.g. "allow"
    let rules: [(toolName: String, ruleContent: String)]

    /// The human-readable tail of the first rule, used in button labels.
    /// e.g. "WebFetch domain:www.baidu.com" → "www.baidu.com"
    var displayHint: String {
        guard let first = rules.first else { return "" }
        let content = first.ruleContent
        if content.isEmpty { return first.toolName }
        // Strip common prefixes like "domain:" or "path:"
        if let colonIdx = content.firstIndex(of: ":") {
            return String(content[content.index(after: colonIdx)...])
        }
        return content
    }

    /// Rules formatted for Claude Code's `permissions.allow` array in settings.
    /// Each entry is `"<toolName>(<ruleContent>)"`, or `"<toolName>"` if no content.
    var formattedRules: [String] {
        rules.map { rule in
            rule.ruleContent.isEmpty ? rule.toolName : "\(rule.toolName)(\(rule.ruleContent))"
        }
    }
}

struct AskRequest: Identifiable {
    let id: String
    let sessionId: String
    let question: String
    let header: String
    var options: [(label: String, description: String)] = []
    /// The CLI asks the user to tick several options and submit them together.
    /// Dropping this field used to render such a question as a single-choice
    /// card: the first click answered it and the rest of the selection was lost.
    var multiSelect: Bool = false
}

private struct PendingRequest {
    /// Closure that writes a response body back to the waiting helper
    /// binary (via the UDS connection) and closes the fd. Fires at most
    /// once; safe to call from the HookServer queue or the expiry sweeper.
    let reply: (Data) -> Void
    let type: RequestType
    /// For permission requests, the suggestion payload we received — needed to
    /// build `updatedPermissions` when the user picks "allow and don't ask again".
    let allowSuggestion: PermissionSuggestion?
    /// For ask requests, the original tool_input from Claude Code (containing
    /// the `questions` array). Needed to construct the `updatedInput` field
    /// of the hook response so Claude can pre-fill the AskUserQuestion tool's
    /// `answers` field and skip the terminal fallback UI.
    let originalToolInput: [String: Any]?
    /// When this request was queued, used by the expiry sweeper to drop
    /// stale entries (e.g. Claude Code session died before responding,
    /// user dismissed banner without interacting, test fixture leaked).
    let createdAt: Date
    /// Owning session, so the sweeper can take the matching banner off
    /// screen after the connection is released.
    let sessionId: String
    /// Which CLI sent this request — decides how a denial reason is worded.
    let origin: PermissionOrigin
}

private enum RequestType {
    case permission
    case ask
}

/// What the user picked in the Coder Island permission banner.
enum PermissionDecisionKind {
    case allow        // once
    case allowAlways  // allow + persist via updatedPermissions
    case deny
}
