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

    /// Every `PreToolUse` call seen in the last
    /// `preToolUseCorrelationWindow`, kept so a permission/ask card can adopt
    /// the `tool_use_id` its platform failed to report.
    ///
    /// Claude Code's `PermissionRequest` carries no id (ADR 0006), but the
    /// `PreToolUse` relay sees the same call a moment earlier with the id
    /// attached and byte-identical `tool_input` (measured 2026-12-04: same
    /// second, 33/33 requests paired). Entries are consumed when a card adopts
    /// their id and dropped when the call finishes or the window passes.
    private var recentPreToolUses: [RecentPreToolUse] = []

    /// Cards we can show but not answer — currently CodeBuddy questions, which
    /// never reach PermissionRequest. They hold no connection, so they are kept
    /// apart from `pendingRequests` and simply disappear when the question is
    /// answered in the terminal or the TTL runs out.
    private var noticeCards: [String: NoticeCard] = [:]
    private let queue = DispatchQueue(label: "com.coderisland.hookserver")

    /// Published for UI to observe
    var onPermissionRequest: ((PermissionRequest) -> Void)?
    var onAskQuestion: ((AskRequest) -> Void)?

    /// Resolves the session id a hook reported onto the id this app keys the
    /// session by. Set by `AppDelegate`; `nil` means "take it as reported",
    /// which is the pre-/clear behaviour.
    var canonicalSessionId: ((String, Int32?) -> String)?

    /// Invoked when a pending request is retired without a decision: the
    /// asker is gone, the tool call it was waiting on already finished, or
    /// the TTL ran out. Without this the connection is closed but the banner
    /// stays on screen, and every button on it is a no-op because the entry
    /// is already gone. See docs/adr/0006-retire-cards-on-causal-evidence-only.md.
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

    /// Qoder's lifecycle relay (ADR 0016). The GUI writes no transcript a
    /// scanner could poll and has no per-session process, so these events are
    /// the only proof a Qoder session exists — AgentManager records them into
    /// its own registry rather than the generic applyHookEvent path, which
    /// requires a row the scan has already discovered. Wired to
    /// `AgentManager.applyQoderHookEvent` by AppDelegate.
    var onQoderLifecycleEvent: ((_ eventName: String,
                                 _ sessionId: String,
                                 _ cwd: String?,
                                 _ toolName: String?,
                                 _ toolInput: [String: Any]?,
                                 _ errorMessage: String?) -> Void)?

    /// Invoked by the CodeArts plugin to make its session visible. CodeArts
    /// keeps sessions in a SQLite database rather than a per-session file, so
    /// there is nothing for the scanners to poll; the plugin is the only
    /// source that knows a session exists. Wired to
    /// `AgentManager.registerCodeArtsSession` by AppDelegate.
    var onCodeArtsSession: ((_ sessionId: String,
                             _ pid: Int32,
                             _ cwd: String?) -> Void)?

    /// Invoked for every ZCode hook payload (permission-zc / event-zc). ZCode
    /// sessions have no transcript or database this app can poll — the hook
    /// stream is the only source that knows a session exists, so every event
    /// doubles as a heartbeat. Wired to `AgentManager.registerZcodeSession`
    /// by AppDelegate. `eventName` is the hook_event_name carried by event-zc
    /// payloads (nil for permission-zc).
    var onZcodeSession: ((_ sessionId: String,
                          _ pid: Int32?,
                          _ cwd: String?,
                          _ eventName: String?) -> Void)?

    private init() {}

    func start() {
        let server = HookServerSocket(queue: queue)
        do {
            try server.start { [weak self] action, payload, peer, reply in
                self?.handleRequest(
                    actionLine: action, payloadData: payload, peer: peer, reply: reply
                )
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

    private func handleRequest(
        actionLine: String,
        payloadData: Data,
        peer: HookServerSocket.Peer,
        reply: @escaping (Data) -> Void
    ) {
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
        // Qoder's hook protocol is Claude-shaped end to end (ADR 0016), so its
        // permission action reuses the Claude denial wording; only the origin
        // needs to be distinct so cards and capability switches know the agent.
        // `question-ca` is CodeArts too: same plugin, same process, and its
        // answer goes back in CodeArts' shape rather than Claude's (ADR 0019).
        let origin: PermissionOrigin = action == "permission-cb" ? .codebuddy
            : ((action == "permission-ca" || action == "question-ca") ? .codeArts
            : (action == "permission-qoder" ? .qoder : .claude))

        // The id of the tool call this request is about — the only key that
        // lets a later lifecycle event name *this* card instead of guessing
        // from the session. CodeBuddy sends both `tool_use_id` and `call_id`;
        // Claude Code's PermissionRequest sends neither, so its cards adopt
        // the id from the `PreToolUse` relay for the same call (see
        // `inheritToolUseId`) and otherwise stay nil until TTL.
        let reportedToolUseId = HookServer.toolUseId(in: json)

        // Capability gate. When the platform's "notify" switch is off we answer
        // "no decision" straight away: the agent falls back to its own prompt
        // instead of blocking until TTL. This is deliberately done here rather
        // than by uninstalling hooks — toggling stays instant and touches no
        // platform config file.
        let carriesDecision = action == "permission" || action == "permission-cb"
            || action == "permission-ca" || action == "permission-qoder"
            || action == "ask" || action == "question-ca"
        if carriesDecision,
           !AgentCapabilitySettings.isEnabled(.notify, for: origin.agentType) {
            debugLog("[HookServer] notify disabled for \(origin.agentType.rawValue), replying no decision")
            reply(Data("{}".utf8))
            return
        }

        switch action {
        case "session-ca":
            // CodeArts: the plugin announces a session so the notch can show it.
            // Nothing to decide and nothing to wait for, so it is answered the
            // same way a lifecycle event is.
            HookServer.traceEventIngress(
                eventName: "SessionReport",
                sessionId: reportedSessionId,
                agentId: nil,
                toolName: nil,
                pid: hookPid
            )
            let cwd = json["cwd"] as? String
            DispatchQueue.main.async { [weak self] in
                self?.onCodeArtsSession?(reportedSessionId, hookPid ?? 0, cwd)
            }
            reply(Data("{}".utf8))

        case "permission", "permission-cb", "permission-qoder":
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

            // Claude reports no `tool_use_id` on PermissionRequest (ADR 0006).
            // The `PreToolUse` relay saw this exact call a moment ago with the
            // id attached, so adopt it when the match is unique; otherwise the
            // card keeps nil and ends by TTL, exactly as before.
            let toolUseId = reportedToolUseId ?? inheritToolUseId(
                sessionId: sessionId,
                toolName: toolName,
                toolInput: toolInput,
                now: Date()
            )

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
                origin: origin,
                toolUseId: toolUseId,
                peer: peer
            )

            DispatchQueue.main.async {
                self.onPermissionRequest?(request)
            }

        case "permission-ca":
            // CodeArts asks through the plugin's `permission.ask` hook, which
            // blocks until we answer (docs/adr/0008). The payload carries no
            // id — the hook is never given one — so this card can only end by
            // a decision, a dead peer, or TTL.
            // The hook's `tool` field is not reliably a string (measured: it
            // arrived empty), so fall back to what the request is about.
            let rawTool = (json["tool"] as? String) ?? ""
            let permission = (json["permission"] as? String) ?? ""
            let toolName = rawTool.isEmpty
                ? (permission.isEmpty ? "CodeArts" : permission)
                : rawTool
            let patterns = (json["patterns"] as? [String]) ?? []
            let requestKey = (json["request_key"] as? String) ?? ""
            // A retry of an ask already on screen re-points that card at this
            // connection instead of drawing a second one.
            if let existingId = HookServer.rebindTarget(
                forRequestKey: requestKey,
                in: pendingRequests.map { (id: $0.key, dedupeKey: $0.value.dedupeKey) }
            ) {
                // Close the connection the plugin already abandoned: its fd
                // would otherwise sit open against a card nobody answers twice.
                pendingRequests[existingId]?.reply(Data("{}".utf8))
                pendingRequests[existingId]?.reply = reply
                pendingRequests[existingId]?.peer = peer
                HookServer.traceEventIngress(
                    eventName: "PermissionRequestRebind",
                    sessionId: sessionId,
                    agentId: nil,
                    toolName: toolName,
                    pid: hookPid
                )
                return
            }
            HookServer.traceEventIngress(
                eventName: "PermissionRequest",
                sessionId: sessionId,
                agentId: nil,
                toolName: toolName,
                pid: hookPid
            )
            let detail = ([permission] + patterns).filter { !$0.isEmpty }.joined(separator: " · ")
            let request = PermissionRequest(
                id: requestId,
                sessionId: sessionId,
                toolName: toolName,
                description: detail.isEmpty ? toolName : detail,
                toolInput: json,
                cwd: (json["cwd"] as? String) ?? "",
                allowSuggestion: nil,
                origin: .codeArts
            )
            pendingRequests[requestId] = PendingRequest(
                reply: reply,
                type: .permission,
                allowSuggestion: nil,
                originalToolInput: nil,
                createdAt: Date(),
                sessionId: sessionId,
                origin: .codeArts,
                toolUseId: nil,
                peer: peer,
                dedupeKey: requestKey.isEmpty ? nil : requestKey
            )
            DispatchQueue.main.async {
                self.onPermissionRequest?(request)
            }

        case "question-ca":
            // CodeArts asks questions on its own bus, and the plugin is the only
            // thing inside that process that can answer them: `ctx.serverUrl` is
            // nominal and nothing listens, so the app cannot POST by itself
            // (AGENTS §7.1 item 32, docs/adr/0019). This action therefore holds
            // the connection until the card is answered or voided, and the
            // plugin turns our body into the kernel call.
            //
            // Only single-question asks come here — the card answers one question
            // at a time, so the plugin relays anything longer as the read-only
            // notice card it already was.
            let questionRequestId = (json["request_id"] as? String) ?? ""
            let askToolInput = json["tool_input"] as? [String: Any] ?? [:]
            // A retry of an ask already on screen re-points that card at this
            // connection instead of drawing a second one — same `rebindTarget`
            // discipline as `permission-ca` above.
            if let existingId = HookServer.rebindTarget(
                forRequestKey: questionRequestId,
                in: pendingRequests.map { (id: $0.key, dedupeKey: $0.value.dedupeKey) }
            ) {
                // Close the connection the plugin already abandoned.
                pendingRequests[existingId]?.reply(Data("{}".utf8))
                pendingRequests[existingId]?.reply = reply
                pendingRequests[existingId]?.peer = peer
                HookServer.traceEventIngress(
                    eventName: "QuestionRebind",
                    sessionId: sessionId,
                    agentId: nil,
                    toolName: "question",
                    pid: hookPid
                )
                return
            }
            guard let fields = HookServer.questionFields(from: askToolInput) else {
                // No question text we can show: say "no decision" at once so the
                // plugin falls back to notifying and the TUI keeps its prompt.
                HookServer.traceEventIngress(
                    eventName: "QuestionRequestUnparsed",
                    sessionId: sessionId,
                    agentId: nil,
                    toolName: "question",
                    pid: hookPid
                )
                reply(Data("{}".utf8))
                return
            }
            HookServer.traceEventIngress(
                eventName: "QuestionRequest",
                sessionId: sessionId,
                agentId: nil,
                toolName: "question",
                pid: hookPid
            )
            let ask = AskRequest(
                id: requestId,
                sessionId: sessionId,
                question: fields.title,
                header: fields.header,
                options: fields.options,
                multiSelect: false,
                readOnly: false
            )
            pendingRequests[requestId] = PendingRequest(
                reply: reply,
                type: .ask,
                allowSuggestion: nil,
                originalToolInput: askToolInput,
                createdAt: Date(),
                sessionId: sessionId,
                origin: .codeArts,
                toolUseId: questionRequestId.isEmpty ? nil : questionRequestId,
                peer: peer,
                dedupeKey: questionRequestId.isEmpty ? nil : questionRequestId
            )
            DispatchQueue.main.async {
                self.onAskQuestion?(ask)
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
            let fields = HookServer.questionFields(from: toolInput)

            // Same inheritance as the permission branch: an AskUserQuestion
            // answered in the terminal completes its call right away, so the
            // card can be retired on `PostToolUse` instead of waiting for TTL.
            let toolUseId = reportedToolUseId ?? inheritToolUseId(
                sessionId: sessionId,
                toolName: "AskUserQuestion",
                toolInput: toolInput,
                now: Date()
            )

            let request = AskRequest(
                id: requestId,
                sessionId: sessionId,
                question: fields?.title ?? "Question from Claude",
                header: fields?.header ?? "",
                options: fields?.options ?? [],
                multiSelect: fields?.multiSelect ?? false
            )

            pendingRequests[requestId] = PendingRequest(
                reply: reply,
                type: .ask,
                allowSuggestion: nil,
                originalToolInput: toolInput,
                createdAt: Date(),
                sessionId: sessionId,
                origin: .claude,
                toolUseId: toolUseId,
                peer: peer
            )
            debugLog("[HookServer] Ask request created: id=\(requestId) q=\(request.question) opts=\(request.options.count)")

            DispatchQueue.main.async {
                debugLog("[HookServer] Calling onAskQuestion callback")
                self.onAskQuestion?(request)
            }

        case "permission-zc":
            // ZCode's PermissionRequest hook. The card is read-only — the
            // decision belongs to ZCode's own dialog — so the hook is
            // answered "no decision" immediately and never holds the
            // connection. ZCode still shows its own prompt; the card ends
            // when the session's PostToolUse / PostToolUseFailure / Stop
            // proves the call is no longer blocked, or by TTL (ADR 0015).
            HookServer.dumpPayload(path: "/permission-zc", body: body)

            let toolName = (json["tool_name"] as? String)
                ?? (json["toolName"] as? String)
                ?? "Unknown"
            let toolInput = (json["tool_input"] as? [String: Any])
                ?? (json["toolInput"] as? [String: Any])
                ?? [:]
            HookServer.traceEventIngress(
                eventName: "PermissionRequest",
                sessionId: sessionId,
                agentId: nil,
                toolName: toolName,
                pid: hookPid
            )

            // Register the session before the card is dispatched so the
            // card lands on a row instead of starting life as an orphan.
            // The canonical id (not the reported one) is what the row and
            // the card are keyed by — one key everywhere.
            DispatchQueue.main.async { [weak self] in
                self?.onZcodeSession?(sessionId, hookPid, json["cwd"] as? String, nil)
            }

            if AgentCapabilitySettings.isEnabled(.notify, for: .zcode) {
                // A permission ask for AskUserQuestion should quote the
                // question, not its raw JSON; everything else gets the
                // one-line tool description.
                let description: String
                if toolName == "AskUserQuestion",
                   let fields = HookServer.questionFields(from: toolInput) {
                    description = fields.title
                } else {
                    description = describeToolInput(tool: toolName, input: toolInput)
                }
                attachQuestionCard(
                    fields: nil,
                    sessionId: sessionId,
                    toolUseId: HookServer.toolUseId(in: json),
                    fallbackQuestion: description.isEmpty
                        ? "ZCode needs your permission to run a tool"
                        : description,
                    sourceToolName: toolName
                )
            }

            reply(Data("{}".utf8))

        case "event", "event-cb", "event-ca", "event-zc", "event-qoder":
            // Generic lifecycle event relay for PreToolUse / PostToolUse /
            // PostToolUseFailure / Stop / StopFailure / UserPromptSubmit.
            // These don't need to wait for a UI decision — respond with an
            // empty hook output immediately so the CLI is never blocked.
            //
            // `event-cb` is the same relay, delivered by CodeBuddy's launcher.
            // `event-ca` is delivered by the CodeArts plugin, which runs inside
            // the agent process — its `hook_event_name` values are CodeArts'
            // own bus events (currently only `session.idle`).
            // `event-qoder` is delivered by Qoder's launcher (ADR 0016): the
            // GUI writes no transcript a scanner could poll, so its events go
            // to a dedicated callback that creates and updates the session's
            // registry entry instead of the generic applyHookEvent path.
            // The action is the only part of the wire that states which CLI
            // sent the payload, and it is what lets `PreToolUse` mean
            // "a question is on screen" on one platform without meaning that
            // on the other: Claude's AskUserQuestion reaches us as a real
            // `ask` request and must not also become a notice card.
            let isCodeBuddyEvent = action == "event-cb"
            let isCodeArtsEvent = action == "event-ca"
            let isZcodeEvent = action == "event-zc"
            let isQoderEvent = action == "event-qoder"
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

            // The id relay for platforms whose PermissionRequest reports no
            // `tool_use_id` (Claude, ADR 0006). A PreToolUse is remembered for
            // a few seconds so the card for the same call can adopt its id; any
            // later event naming that call means it is over, so the record is
            // dropped and can never be adopted by an unrelated card.
            if let eventToolUseId = HookServer.toolUseId(in: json) {
                if eventName == "PreToolUse" {
                    rememberPreToolUse(
                        sessionId: sessionId,
                        toolName: toolName ?? "",
                        toolInput: toolInput ?? [:],
                        toolUseId: eventToolUseId,
                        at: Date()
                    )
                } else {
                    forgetPreToolUse(id: eventToolUseId)
                }
            }

            // ZCode has no pollable session store, so every event doubles as
            // a heartbeat. Registered before the lifecycle dispatch (both go
            // through the main queue, FIFO) so applyHookEvent finds the row
            // even on the very first event after launch. Canonical id — same
            // key as the row and the card.
            if isZcodeEvent {
                DispatchQueue.main.async { [weak self] in
                    self?.onZcodeSession?(sessionId, hookPid, json["cwd"] as? String, eventName)
                }
            }

            // These two are the only candidates for "the CLI is waiting for the
            // user" on CodeBuddy, whose questions never reach PermissionRequest.
            // Keeping their full payload is what lets the next round decide
            // whether a question is a tool call at all — the ingress line alone
            // cannot say.
            if eventName == "Notification" || eventName == "PreToolUse" {
                HookServer.dumpPayload(path: "/\(eventName)", body: body)
            }

            // An event naming the exact tool call a card is waiting on is
            // proof that call is over — the decision was made somewhere else
            // (the CLI's own dialog). An event naming any other call, or no
            // call at all, says nothing about the card and must not touch it:
            // parallel tool calls finish while a card is still pending, and
            // that used to dismiss every card of the session.
            if let eventToolUseId = HookServer.toolUseId(in: json) {
                let completed = pendingRequests
                    .filter {
                        HookServer.eventCompletesPendingRequest(
                            eventToolUseId: eventToolUseId,
                            pendingToolUseId: $0.value.toolUseId
                        )
                    }
                    .map(\.key)
                for id in completed {
                    retire(requestId: id, reason: "tool-completed")
                }
            }

            // CodeBuddy questions never reach PermissionRequest, so the card has
            // to come from an event. `PreToolUse` is the better source: the same
            // payload carries `tool_use_id` and the full `questions` array, so
            // the card needs neither the transcript nor a session-wide guess to
            // be retired (see HANDOFF §8 item 1). The notification below stays
            // as the fallback for payloads that do not name a tool call.
            if isCodeBuddyEvent, eventName == "PreToolUse", toolName == "AskUserQuestion" {
                attachQuestionCard(
                    fields: toolInput.flatMap { HookServer.questionFields(from: $0) },
                    sessionId: sessionId,
                    toolUseId: HookServer.toolUseId(in: json),
                    fallbackQuestion: "This agent is waiting for you to answer a question"
                )
            }

            // CodeArts asks questions inside its own TUI, so the bus event the
            // plugin relays is the only proof one exists. This branch is now the
            // fallback: a single-question ask arrives as `question-ca` and is
            // answerable, while anything the card cannot answer (several
            // questions in one ask) still lands here as the read-only notice
            // card CodeBuddy questions use. Retiring by the request id the
            // `.replied` half carries is what keeps a parallel question in the
            // same session from being dismissed by mistake.
            if isCodeArtsEvent, eventName == "QuestionAsked" {
                attachQuestionCard(
                    fields: toolInput.flatMap { HookServer.questionFields(from: $0) },
                    sessionId: sessionId,
                    toolUseId: HookServer.toolUseId(in: json),
                    fallbackQuestion: "CodeArts is waiting for you to answer a question",
                    sourceToolName: "question"
                )
            } else if isCodeArtsEvent,
                    eventName == "QuestionAnswered" || eventName == "QuestionRejected" {
                retireNoticeCards(
                    sessionId: sessionId,
                    toolUseId: HookServer.toolUseId(in: json),
                    reason: "tool-completed"
                )
            }

            // CodeBuddy questions never reach PermissionRequest, so the only
            // evidence they exist is the "permission prompt" notification the
            // CLI emits when it blocks on one. The transcript path it carries
            // is what lets us show the actual question instead of a generic
            // "something is waiting".
            if eventName == "Notification" {
                handleQuestionNotification(json, sessionId: sessionId)
            } else if eventName == "PostToolUse", toolName == "AskUserQuestion" {
                // The user answered it in the terminal; the tool call is over.
                retireNoticeCards(
                    sessionId: sessionId,
                    toolUseId: HookServer.toolUseId(in: json),
                    reason: "tool-completed"
                )
            }

            // ZCode's permission card is read-only and its decision happened
            // in ZCode's own dialog. Tool calls are serial within a session,
            // so any of these three events proves the blocked call is no
            // longer blocked: the tool ran, it was refused, or the turn ended.
            if isZcodeEvent,
               eventName == "PostToolUse" || eventName == "PostToolUseFailure"
                   || eventName == "Stop" {
                retireNoticeCards(
                    sessionId: sessionId,
                    toolUseId: HookServer.toolUseId(in: json),
                    reason: "tool-completed"
                )
            }

            // Respond right away so the shell script / Claude Code unblock.
            reply(Data("{}".utf8))

            let sid = sessionId  // captured
            DispatchQueue.main.async {
                if isQoderEvent {
                    self.onQoderLifecycleEvent?(
                        eventName, sid, json["cwd"] as? String,
                        toolName, toolInput, errorMessage
                    )
                } else {
                    self.onLifecycleEvent?(
                        eventName, sid, agentId, toolName, toolInput, errorMessage
                    )
                }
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
            HookServer.traceAnswer(
                requestId: requestId,
                sessionId: pending.sessionId,
                decision: decision.traceName,
                age: Date().timeIntervalSince(pending.createdAt)
            )
            pending.reply(Data(body.utf8))
        }
    }

    /// Back-compat shim so older callers still compile.
    func respondToPermission(requestId: String, allow: Bool) {
        respondToPermission(requestId: requestId, decision: allow ? .allow : .deny)
    }

    /// The id of the tool call a payload is talking about, if it names one.
    /// CodeBuddy carries both `call_id` and `tool_use_id` (same value);
    /// Claude Code's PostToolUse carries only `tool_use_id`, and its
    /// PermissionRequest carries neither.
    static func toolUseId(in json: [String: Any]) -> String? {
        let raw = (json["tool_use_id"] as? String) ?? (json["call_id"] as? String)
        guard let id = raw, !id.isEmpty else { return nil }
        return id
    }

    /// A lifecycle event only resolves a pending request when it names the
    /// exact tool call that request is waiting on. Everything else is not
    /// evidence: another call finishing, an event type that carries no id at
    /// all (Stop, UserPromptSubmit), or a card that never had an id because
    /// its platform doesn't report one (Claude Code's PermissionRequest).
    /// Pure so the rule is testable without a socket — see ParserTests.
    static func eventCompletesPendingRequest(
        eventToolUseId: String?,
        pendingToolUseId: String?
    ) -> Bool {
        guard let eventId = eventToolUseId, !eventId.isEmpty,
              let pendingId = pendingToolUseId, !pendingId.isEmpty else { return false }
        return eventId == pendingId
    }

    /// How long a `PreToolUse` record stays available for a card to adopt.
    /// Measured 2026-12-04: PreToolUse and PermissionRequest arrive in the same
    /// second, so ten seconds is already generous — and keeping it short is
    /// what stops a stale entry from an auto-allowed call being paired with a
    /// card that has nothing to do with it.
    static let preToolUseCorrelationWindow: TimeInterval = 10

    /// Ceiling on the record table; only a burst of parallel calls can reach it.
    static let maxRecentPreToolUses = 64

    /// Deterministic JSON for exact input comparison. `JSONSerialization` does
    /// not promise key order and the two hooks are decoded independently, so
    /// unsorted serialization could produce different strings for one call.
    static func canonicalToolInputKey(_ input: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(
                  withJSONObject: input, options: [.sortedKeys]
              ) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The tool call a card with no reported id most plausibly belongs to.
    ///
    /// Only an exact match on session, tool name and canonicalized input
    /// counts, and only when exactly one fresh candidate exists. Two candidates
    /// mean the same call was made twice within the window and we cannot say
    /// which one prompted; per ADR 0006 that is no evidence, so the card keeps
    /// nil and ends by TTL rather than risk retiring the wrong one.
    /// Pure so the rule is testable without a socket — see ParserTests.
    static func inheritedToolUseId(
        from candidates: [RecentPreToolUse],
        sessionId: String,
        toolName: String,
        inputKey: String,
        now: Date,
        window: TimeInterval = preToolUseCorrelationWindow
    ) -> String? {
        guard !inputKey.isEmpty else { return nil }
        let matches = candidates.filter {
            $0.sessionId == sessionId
                && $0.toolName == toolName
                && $0.inputKey == inputKey
                && now.timeIntervalSince($0.createdAt) >= 0
                && now.timeIntervalSince($0.createdAt) <= window
        }
        guard matches.count == 1 else { return nil }
        return matches[0].toolUseId
    }

    /// The card a CodeArts retry belongs to, or nil when it is a new ask.
    ///
    /// The plugin re-sends an ask whose connection died before any reply
    /// arrived, and both attempts carry the same `request_key`. Without this
    /// match the retry draws a second card for one decision, and answering
    /// either leaves the other hanging until TTL. An empty or missing key
    /// never matches, so every other platform — and every ask from an older
    /// plugin — keeps the one-connection-one-card behaviour.
    static func rebindTarget(
        forRequestKey key: String?,
        in entries: [(id: String, dedupeKey: String?)]
    ) -> String? {
        guard let key, !key.isEmpty else { return nil }
        return entries.first { $0.dedupeKey == key }?.id
    }

    /// The fields a question card needs. Both sources of a question carry them
    /// in the same `tool_input` shape: Claude's `PermissionRequest`, and
    /// CodeBuddy's `PreToolUse` (measured 2026-10-21 — full `questions` array
    /// plus `tool_use_id`).
    struct QuestionFields {
        let header: String
        let question: String
        let options: [(label: String, description: String)]
        let multiSelect: Bool

        /// Header first: it is what the CLI's own UI shows as the tab label and
        /// what the user scans before the question text.
        var title: String {
            header.isEmpty ? question : "[\(header)] \(question)"
        }
    }

    static func questionFields(from toolInput: [String: Any]) -> QuestionFields? {
        guard let questions = toolInput["questions"] as? [[String: Any]],
              let first = questions.first,
              let text = first["question"] as? String,
              !text.isEmpty else { return nil }
        let options = (first["options"] as? [[String: Any]] ?? []).compactMap {
            option -> (label: String, description: String)? in
            guard let label = option["label"] as? String else { return nil }
            return (label: label, description: option["description"] as? String ?? "")
        }
        return QuestionFields(
            header: first["header"] as? String ?? "",
            question: text,
            options: options,
            multiSelect: first["multiSelect"] as? Bool ?? false
        )
    }

    // MARK: - PreToolUse id relay
    //
    // Claude Code's PermissionRequest reports no `tool_use_id` (ADR 0006), so
    // its cards used to end only by TTL. The same call is relayed as a
    // `PreToolUse` a moment earlier *with* the id, which lets a card adopt it
    // and be retired by the existing exact match once the call finishes.
    // These helpers run on the hook queue, like every other table mutation.

    private func rememberPreToolUse(
        sessionId: String,
        toolName: String,
        toolInput: [String: Any],
        toolUseId: String,
        at now: Date
    ) {
        guard let key = HookServer.canonicalToolInputKey(toolInput) else { return }
        prunePreToolUses(now: now)
        recentPreToolUses.append(
            RecentPreToolUse(
                sessionId: sessionId,
                toolName: toolName,
                inputKey: key,
                toolUseId: toolUseId,
                createdAt: now
            )
        )
        let overflow = recentPreToolUses.count - HookServer.maxRecentPreToolUses
        if overflow > 0 {
            recentPreToolUses.removeFirst(overflow)
        }
    }

    /// A call named by a later event is over, so its record can never be the
    /// one a new card should adopt.
    private func forgetPreToolUse(id: String) {
        recentPreToolUses.removeAll { $0.toolUseId == id }
    }

    private func prunePreToolUses(now: Date) {
        recentPreToolUses.removeAll {
            now.timeIntervalSince($0.createdAt) > HookServer.preToolUseCorrelationWindow
        }
    }

    /// The id a card should carry when its platform reported none. Consumes
    /// the record: one `PreToolUse` belongs to exactly one card.
    private func inheritToolUseId(
        sessionId: String,
        toolName: String,
        toolInput: [String: Any],
        now: Date
    ) -> String? {
        guard let key = HookServer.canonicalToolInputKey(toolInput) else { return nil }
        prunePreToolUses(now: now)
        guard let id = HookServer.inheritedToolUseId(
            from: recentPreToolUses,
            sessionId: sessionId,
            toolName: toolName,
            inputKey: key,
            now: now
        ) else { return nil }
        forgetPreToolUse(id: id)
        return id
    }

    /// End a pending request without producing a decision for the agent.
    /// Every non-answer ending goes through here so the three things that
    /// must happen together never drift apart: the table entry dies, the
    /// waiting helper is released, and the card leaves the screen.
    private func retire(requestId: String, reason: String) {
        guard let pending = pendingRequests.removeValue(forKey: requestId) else { return }
        pending.reply(Data("{}".utf8))
        HookServer.traceRetire(
            requestId: requestId,
            sessionId: pending.sessionId,
            reason: reason,
            age: Date().timeIntervalSince(pending.createdAt),
            pid: pending.peer.pid
        )
        // Report the exact request, not its session: one session can hold
        // several pending requests.
        DispatchQueue.main.async { [weak self] in
            self?.onRequestExpired?(requestId)
        }
    }

    /// Turn CodeBuddy's "needs your permission to use AskUserQuestion" into a
    /// read-only card. Idle notifications ("waiting for your input") are a
    /// different thing and must not produce a card — they fire at the end of
    /// every turn.
    ///
    /// Kept as the fallback: `PreToolUse` is the primary source now, but an
    /// install whose `PreToolUse` entry is missing or a payload that carries no
    /// question fields still gets a card here.
    private func handleQuestionNotification(_ json: [String: Any], sessionId: String) {
        guard (json["notification_type"] as? String) == "permission_prompt" else { return }
        let message = json["message"] as? String ?? ""
        guard message.contains("AskUserQuestion") else { return }

        attachQuestionCard(
            fields: HookServer.pendingQuestion(fromTranscriptPath: json["transcript_path"] as? String),
            sessionId: sessionId,
            toolUseId: HookServer.toolUseId(in: json),
            fallbackQuestion: "This agent is waiting for you to answer a question"
        )
    }

    /// Show a read-only question card. Both sources go through here so every
    /// card carries the tool call it belongs to and is retired the same way.
    /// `sourceToolName` feeds the ingress trace only; the established caller
    /// (CodeBuddy questions) keeps its historical label.
    private func attachQuestionCard(
        fields: HookServer.QuestionFields?,
        sessionId: String,
        toolUseId: String?,
        fallbackQuestion: String,
        sourceToolName: String = "AskUserQuestion"
    ) {
        // One card per session: a second prompt while one is on screen is noise
        // and would leave a card behind that nothing can retire.
        guard !noticeCards.values.contains(where: { $0.sessionId == sessionId }) else { return }

        let request = AskRequest(
            id: UUID().uuidString,
            sessionId: sessionId,
            question: fields?.title ?? fallbackQuestion,
            header: fields?.header ?? "",
            options: fields?.options ?? [],
            multiSelect: fields?.multiSelect ?? false,
            readOnly: true
        )
        noticeCards[request.id] = NoticeCard(
            id: request.id, sessionId: sessionId, createdAt: Date(), toolUseId: toolUseId
        )
        HookServer.traceEventIngress(
            eventName: "NoticeCard", sessionId: sessionId, agentId: nil,
            toolName: sourceToolName, pid: nil
        )
        DispatchQueue.main.async { [weak self] in
            self?.onAskQuestion?(request)
        }
    }

    /// Retire a finished question's card. With a tool call id in hand only the
    /// card waiting on that exact call is proof — a parallel question in the
    /// same session must stay. A card whose source reported no id (the
    /// notification fallback) can only be matched by session.
    private func retireNoticeCards(sessionId: String, toolUseId: String?, reason: String) {
        let ids = noticeCards.filter { _, card in
            guard card.sessionId == sessionId else { return false }
            guard let toolUseId else { return true }
            guard let cardToolUseId = card.toolUseId else { return true }
            return HookServer.eventCompletesPendingRequest(
                eventToolUseId: toolUseId,
                pendingToolUseId: cardToolUseId
            )
        }.map(\.key)
        for id in ids {
            guard let card = noticeCards.removeValue(forKey: id) else { continue }
            HookServer.traceRetire(
                requestId: id, sessionId: sessionId, reason: reason,
                age: Date().timeIntervalSince(card.createdAt), pid: nil
            )
            DispatchQueue.main.async { [weak self] in
                self?.onRequestExpired?(id)
            }
        }
    }

    /// The question behind a CodeBuddy transcript: its `function_call` lines
    /// carry the tool arguments as a JSON string. Reads only the tail, and only
    /// as far back as needed for the most recent question.
    static func pendingQuestion(fromTranscriptPath path: String?) -> QuestionFields? {
        guard let path, let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 512 * 1024
        let start = end > window ? end - window : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(),
              let text = String(data: data, encoding: .utf8) else { return nil }

        for line in text.split(separator: "\n").reversed() {
            guard line.contains("AskUserQuestion"),
                  let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  (object["type"] as? String) == "function_call",
                  (object["name"] as? String) == "AskUserQuestion" else { continue }

            var input: [String: Any]?
            if let raw = object["arguments"] as? String {
                input = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any]
            } else {
                input = object["arguments"] as? [String: Any]
            }
            guard let first = (input?["questions"] as? [[String: Any]])?.first else { continue }

            return questionFields(from: ["questions": [first]])
        }
        return nil
    }

    private struct NoticeCard {
        let id: String
        let sessionId: String
        let createdAt: Date
        /// The tool call this card belongs to, when its source named one.
        /// `PreToolUse` does; CodeBuddy's `Notification` does not.
        let toolUseId: String?
    }

    /// Dismiss a permission request here without deciding: reply "no decision"
    /// so the CLI falls back to its own terminal prompt. This is the card's
    /// corner ×, and it is what makes "jump back and answer there" possible
    /// without first denying.
    func cancelPermission(requestId: String) {
        queue.async {
            self.retire(requestId: requestId, reason: "dismissed")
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
        // CodeArts speaks opencode's vocabulary, not Claude's: its plugin reads
        // `status` straight out of the reply and assigns it to the hook output
        // (docs/adr/0008). Translating here keeps every platform's shape in one
        // place instead of teaching the plugin to parse a Claude-specific body.
        if origin == .codeArts {
            switch decision {
            case .allow, .allowAlways, .allowAutoMode: return #"{"status":"allow"}"#
            case .deny: return #"{"status":"deny"}"#
            }
        }

        var decisionObj: [String: Any] = [:]
        switch decision {
        case .allow:
            decisionObj["behavior"] = "allow"
        case .allowAutoMode:
            // Same channel as "don't ask again", different update type: the CLI
            // applies `setMode` to this session and stops asking entirely,
            // deferring each call to auto mode's classifier instead.
            decisionObj["behavior"] = "allow"
            decisionObj["updatedPermissions"] = [[
                "type": "setMode",
                "mode": "auto",
                "destination": "session"
            ]]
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
            // "user denied" notice, so it must stay unwrapped. (CodeArts never
            // reaches here — it answered with its own status above.)
            if origin == .codebuddy {
                decisionObj["message"] = text.isEmpty
                    ? "The user denied this tool call. Do not retry it as-is."
                    : "The user denied this tool call. Do not retry it as-is. Instead, do this: \(text)"
            } else {
                decisionObj["message"] = text.isEmpty ? "Denied in Coder Island" : text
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
            let body = HookServer.buildAskReplyBody(
                origin: pending.origin,
                originalToolInput: pending.originalToolInput,
                answer: answer
            )
            HookServer.traceAnswer(
                requestId: requestId,
                sessionId: pending.sessionId,
                decision: "answer",
                age: Date().timeIntervalSince(pending.createdAt)
            )
            pending.reply(Data(body.utf8))
        }
    }

    /// User dismissed the question in the notch without answering it.
    /// For Claude that is a real decision: the deny is what makes it stop
    /// waiting (the same outcome as pressing ESC in its own UI), so an empty
    /// object would leave its prompt pending. CodeArts is the opposite case —
    /// see `buildAskCancelBody`.
    func cancelAsk(requestId: String) {
        queue.async {
            guard let pending = self.pendingRequests.removeValue(forKey: requestId) else { return }
            let isVoid = pending.origin == .codeArts
            HookServer.traceAnswer(
                requestId: requestId,
                sessionId: pending.sessionId,
                decision: isVoid ? "void" : "cancel",
                age: Date().timeIntervalSince(pending.createdAt)
            )
            pending.reply(Data(HookServer.buildAskCancelBody(origin: pending.origin).utf8))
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

    /// The body that ends an answered question card. Two shapes, because two
    /// different waiters: Claude takes a `hookSpecificOutput` decision on its
    /// PermissionRequest, while CodeArts takes the plain `answers` array that
    /// the plugin POSTs to its kernel (docs/adr/0019). One question per card,
    /// hence the one-element outer array — `answers` is indexed by question.
    static func buildAskReplyBody(
        origin: PermissionOrigin,
        originalToolInput: [String: Any]?,
        answer: String
    ) -> String {
        guard origin == .codeArts else {
            return buildAskHookOutput(originalToolInput: originalToolInput, answer: answer)
        }
        guard !answer.isEmpty else { return "{}" }
        let output: [String: Any] = ["answers": [[answer]]]
        guard let data = try? JSONSerialization.data(withJSONObject: output, options: []),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    /// `×` on a CodeArts question card is "I am not answering here", not a
    /// reject. POSTing a reject would put an answer the user never gave into
    /// that transcript (AGENTS §6.4, docs/adr/0019 point 4), and the TUI keeps
    /// its own prompt open either way, so voiding loses nothing.
    static func buildAskCancelBody(origin: PermissionOrigin) -> String {
        origin == .codeArts ? "{}" : buildAskCancelHookOutput()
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
        // the configured value instead of up to a minute late, and so a
        // request whose asker died is noticed in the same pass. The
        // sweep is O(n) over a dict that typically holds 0–2 entries.
        timer.schedule(deadline: .now() + 10, repeating: 10)
        timer.setEventHandler { [weak self] in
            self?.sweepPendingRequests()
        }
        timer.resume()
        sweepTimer = timer
    }

    private func sweepPendingRequests() {
        // The 10s tick is the cheapest proof the process is still alive and
        // this queue is not wedged. Four of seven historical exits left no
        // launchd reason at all; a gap between sweep-begin and sweep-end is
        // the only evidence such an exit can produce.
        islandTrace("sweep-begin", "pending=\(pendingRequests.count) notices=\(noticeCards.count)")
        prunePreToolUses(now: Date())

        // A dead peer means nobody can answer *through us*. For a permission
        // request that is decisive — our socket is the only channel. For a
        // question it is not: the CLI renders its own question UI, which can
        // outlive our hook child and still be answerable. Measured 2026-10-21:
        // a question card was retired 18s in by this rule while the CLI was
        // still waiting for the answer, so questions only end by an answer or
        // by the TTL.
        let orphanedIDs = pendingRequests
            .filter { $0.value.type == .permission && !$0.value.peer.isAlive() }
            .map(\.key)
        for id in orphanedIDs {
            retire(requestId: id, reason: "peer-gone")
        }

        let ttl = HookServer.resolvedPendingRequestTTL()
        let createdAt = pendingRequests.mapValues { $0.createdAt }
        let expiredIDs = HookServer.expiredRequestIDs(createdAt: createdAt, now: Date(), ttl: ttl)
        for id in expiredIDs {
            retire(requestId: id, reason: "ttl")
        }

        let cutoff = Date().addingTimeInterval(-ttl)
        let staleNotices = noticeCards.filter { $0.value.createdAt < cutoff }.map(\.key)
        for id in staleNotices {
            guard let card = noticeCards.removeValue(forKey: id) else { continue }
            HookServer.traceRetire(
                requestId: id, sessionId: card.sessionId, reason: "ttl",
                age: Date().timeIntervalSince(card.createdAt), pid: nil
            )
            DispatchQueue.main.async { [weak self] in
                self?.onRequestExpired?(id)
            }
        }

        islandTrace("sweep-end", "pending=\(pendingRequests.count)")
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
        let agent = agentId.map { " agent=\($0.prefix(8))" } ?? ""
        let tool = toolName.map { " tool=\($0)" } ?? ""
        let ppid = pid.map { " ppid=\($0)" } ?? ""
        appendIngress(
            "\(AgentManager.iso8601TraceFormatter.string(from: Date())) \(eventName)"
            + " sid=\(sessionId.prefix(8))\(agent)\(tool)\(ppid)"
        )
    }

    /// Record why a pending request ended without an answer. Without this a
    /// card that vanishes on its own leaves no trace at all, which is how the
    /// old "any progress event means answered" dismissal stayed invisible.
    /// Record that the user answered a card here. Only retirements used to be
    /// logged, so "the card disappeared" had two readings — answered, or
    /// retired — and the log could only prove the second one.
    static func traceAnswer(
        requestId: String,
        sessionId: String,
        decision: String,
        age: TimeInterval
    ) {
        appendIngress(
            "\(AgentManager.iso8601TraceFormatter.string(from: Date())) Answer"
            + " id=\(requestId.prefix(8)) sid=\(sessionId.prefix(8))"
            + " decision=\(decision) age=\(Int(age))s"
        )
    }

    static func traceRetire(
        requestId: String,
        sessionId: String,
        reason: String,
        age: TimeInterval,
        pid: Int32?
    ) {
        let ppid = pid.map { " ppid=\($0)" } ?? ""
        appendIngress(
            "\(AgentManager.iso8601TraceFormatter.string(from: Date())) Retire"
            + " id=\(requestId.prefix(8)) sid=\(sessionId.prefix(8))"
            + " reason=\(reason) age=\(Int(age))s\(ppid)"
        )
    }

    private static func appendIngress(_ line: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/CoderIsland", isDirectory: true)
            .appendingPathComponent("hook-ingress.log")
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let data = "\(line)\n".data(using: .utf8),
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

/// A relayed `PreToolUse` call, kept only long enough for the permission or
/// ask request for the same call to adopt its `tool_use_id`.
struct RecentPreToolUse {
    let sessionId: String
    let toolName: String
    /// Canonical JSON of `tool_input` — see `canonicalToolInputKey`.
    let inputKey: String
    let toolUseId: String
    let createdAt: Date
}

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
        switch origin {
        case .claude: return "Claude"
        case .codebuddy: return "CodeBuddy"
        case .codeArts: return "CodeArts"
        case .zcode: return "ZCode"
        case .qoder: return "Qoder"
        }
    }

    /// Whether "allow and don't ask again" can actually take effect.
    ///
    /// CodeBuddy 2.167.0's interactive path reads `decision.behavior` only and
    /// returns before touching `updatedPermissions`, so the rule is silently
    /// dropped (measured — see `docs/codebuddy-hooks.md` §9). Offering the
    /// button would promise something the platform doesn't do. ZCode's
    /// decision-writeback schema is unverified, and its cards are read-only
    /// anyway, so it is excluded on the same principle.
    var canPersistRule: Bool {
        origin != .codebuddy && origin != .zcode
    }

    /// "Yes, and switch to auto mode" travels the same `updatedPermissions`
    /// channel as a persisted rule: `{type: "setMode", mode: "auto",
    /// destination: "session"}`. Read out of claude 2.1.308 — the
    /// `updatedPermissions` element union includes `setMode`, its `mode` enum is
    /// `acceptEdits/auto/bypassPermissions/default/dontAsk/plan`, and its
    /// `destination` enum is `userSettings/projectSettings/localSettings/
    /// session/cliArg`. `session` keeps it out of the user's settings file.
    ///
    /// Claude only: CodeBuddy returns right after reading `decision.behavior`,
    /// so the update would be dropped and the button would lie — the same
    /// reason `canPersistRule` excludes it.
    var canSwitchToAutoMode: Bool {
        origin == .claude
    }
}

/// Which CLI a permission request came from. The decision schema is identical
/// on both sides — only the wording of the denial reason has to differ, because
/// CodeBuddy replaces its default reason with ours while Claude appends.
enum PermissionOrigin {
    case claude
    case codebuddy
    case codeArts
    case zcode
    case qoder

    /// The platform a request came from, so capability switches can be read
    /// without every call site inventing its own mapping.
    var agentType: AgentType {
        switch self {
        case .claude: return .claudeCode
        case .codebuddy: return .codebuddy
        case .codeArts: return .codeArts
        case .zcode: return .zcode
        case .qoder: return .qoder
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
    /// True when we can see the question but cannot answer it: the card is a
    /// notification and clicking it only brings the user to the terminal.
    /// CodeBuddy questions arrive this way — they never reach PermissionRequest,
    /// so there is no channel to send an answer back.
    var readOnly: Bool = false
}

private struct PendingRequest {
    /// Closure that writes a response body back to the waiting helper
    /// binary (via the UDS connection) and closes the fd. Fires at most
    /// once; safe to call from the HookServer queue or the expiry sweeper.
    /// Mutable because a CodeArts retry re-points it at its own connection.
    var reply: (Data) -> Void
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
    /// The tool call this request is about. Used to retire the card the moment
    /// that exact call finishes. Platforms that report no id (Claude Code)
    /// adopt one from the `PreToolUse` relay; only a card with neither ends by
    /// TTL or by the asker disappearing.
    let toolUseId: String?
    /// The process waiting for our reply. "Still alive" is what makes the
    /// request answerable at all. Mutable for the same reason as `reply`: a
    /// retry re-points the card at the connection that is really waiting.
    var peer: HookServerSocket.Peer
    /// Set only by the CodeArts plugin, which re-sends an ask it got no reply
    /// for. Two connections carrying the same key are the same ask, so the
    /// second one must rebind rather than draw a second card.
    var dedupeKey: String? = nil
}

private enum RequestType {
    case permission
    case ask
}

/// What the user picked in the Coder Island permission banner.
enum PermissionDecisionKind {
    case allow        // once
    case allowAlways  // allow + persist via updatedPermissions
    case allowAutoMode // allow + switch this session to the classifier's auto mode
    case deny

    /// One word for the ingress log. Never sent to the CLI — the wire format
    /// is built by `buildPermissionHookOutput`.
    var traceName: String {
        switch self {
        case .allow: return "allow"
        case .allowAlways: return "allow-always"
        case .allowAutoMode: return "allow-auto"
        case .deny: return "deny"
        }
    }
}
