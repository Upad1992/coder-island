import Foundation

/// A single parser regression test: construct a jsonl transcript fragment
/// from `entries`, feed it to `AgentManager.parseLastMessage`, and assert
/// the returned `SessionState` matches the expectations. Each entry is a
/// `[String: Any]` that will be JSON-encoded as one line.
struct ParserTestCase {
    let name: String
    let entries: [[String: Any]]
    let expectedStatus: AgentStatus
    /// If set, the returned subtitle must contain this substring.
    let expectedSubtitleContains: String?
    /// Freeform note shown in the failure report.
    let note: String?

    init(
        _ name: String,
        entries: [[String: Any]],
        expectedStatus: AgentStatus,
        expectedSubtitleContains: String? = nil,
        note: String? = nil
    ) {
        self.name = name
        self.entries = entries
        self.expectedStatus = expectedStatus
        self.expectedSubtitleContains = expectedSubtitleContains
        self.note = note
    }
}

/// A small pure helper regression test. These cover visibility logic
/// that doesn't need a jsonl fixture but still guards status handling.
struct LogicTestCase {
    let name: String
    let run: () -> Bool
    let note: String?

    init(_ name: String, note: String? = nil, run: @escaping () -> Bool) {
        self.name = name
        self.run = run
        self.note = note
    }
}

/// Runs every parser test case, writes a report to
/// `~/Library/Logs/CoderIsland/parser-tests.log`, and returns a
/// human-readable summary string.
enum ParserTests {
    // MARK: - Entry-building helpers
    //
    // Each helper returns a [String: Any] dictionary that matches the
    // shape Claude Code writes to its session jsonl. We only fill in the
    // fields our parser actually reads — everything else is omitted.

    private static func userText(_ text: String, ts: String = isoTS(0)) -> [String: Any] {
        return [
            "type": "user",
            "timestamp": ts,
            "message": [
                "role": "user",
                "content": [
                    ["type": "text", "text": text]
                ]
            ]
        ]
    }

    private static func userInterrupt(ts: String = isoTS(0)) -> [String: Any] {
        return [
            "type": "user",
            "timestamp": ts,
            "message": [
                "role": "user",
                "content": "[Request interrupted by user for tool use]"
            ]
        ]
    }

    private static func userToolResult(
        toolUseId: String,
        content: String = "ok",
        ts: String = isoTS(0)
    ) -> [String: Any] {
        return [
            "type": "user",
            "timestamp": ts,
            "message": [
                "role": "user",
                "content": [
                    [
                        "type": "tool_result",
                        "tool_use_id": toolUseId,
                        "content": content
                    ]
                ]
            ]
        ]
    }

    private static func assistantThinking(ts: String = isoTS(0)) -> [String: Any] {
        return [
            "type": "assistant",
            "timestamp": ts,
            "uuid": UUID().uuidString,
            "message": [
                "role": "assistant",
                "content": [
                    ["type": "thinking", "thinking": "hmm..."]
                ],
                "stop_reason": NSNull()
            ]
        ]
    }

    private static func assistantToolUse(
        name: String,
        input: [String: Any],
        id: String = "toolu_\(UUID().uuidString.prefix(8))",
        ts: String = isoTS(0)
    ) -> [String: Any] {
        return [
            "type": "assistant",
            "timestamp": ts,
            "uuid": UUID().uuidString,
            "message": [
                "role": "assistant",
                "content": [
                    [
                        "type": "tool_use",
                        "id": id,
                        "name": name,
                        "input": input
                    ]
                ],
                "stop_reason": "tool_use"
            ]
        ]
    }

    private static func assistantTextEndTurn(
        _ text: String,
        ts: String = isoTS(0)
    ) -> [String: Any] {
        return [
            "type": "assistant",
            "timestamp": ts,
            "uuid": UUID().uuidString,
            "message": [
                "role": "assistant",
                "content": [
                    ["type": "text", "text": text]
                ],
                "stop_reason": "end_turn"
            ]
        ]
    }

    /// Claude Code bug case: the final text response is written with a
    /// NULL stop_reason instead of "end_turn". The content is still a
    /// real text block — this should be treated as finished.
    private static func assistantTextNullStop(
        _ text: String,
        ts: String = isoTS(0)
    ) -> [String: Any] {
        return [
            "type": "assistant",
            "timestamp": ts,
            "uuid": UUID().uuidString,
            "message": [
                "role": "assistant",
                "content": [
                    ["type": "text", "text": text]
                ],
                "stop_reason": NSNull()
            ]
        ]
    }

    private static func sidechainAssistantEndTurn(
        _ text: String,
        ts: String = isoTS(0)
    ) -> [String: Any] {
        return [
            "type": "assistant",
            "timestamp": ts,
            "isSidechain": true,
            "uuid": UUID().uuidString,
            "message": [
                "role": "assistant",
                "content": [
                    ["type": "text", "text": text]
                ],
                "stop_reason": "end_turn"
            ]
        ]
    }

    /// Claude Code writes this system entry after its Stop hooks finish
    /// running at the end of a turn. Its presence at the tail is our
    /// authoritative "turn ended" signal, independent of stop_reason.
    private static func systemStopHookSummary(ts: String = isoTS(0)) -> [String: Any] {
        return [
            "type": "system",
            "subtype": "stop_hook_summary",
            "timestamp": ts,
            "hookCount": 0,
            "preventedContinuation": false
        ]
    }

    private static func systemApiError(
        code: String,
        ts: String = isoTS(0)
    ) -> [String: Any] {
        return [
            "type": "system",
            "subtype": "api_error",
            "level": "error",
            "cause": [
                "code": code,
                "path": "https://api.anthropic.com/v1/messages?beta=true",
                "errno": 0
            ],
            "error": [
                "type": NSNull(),
                "cause": [
                    "code": code,
                    "path": "https://api.anthropic.com/v1/messages?beta=true",
                    "errno": 0
                ]
            ],
            "timestamp": ts
        ]
    }

    private static func assistantApiError(
        _ text: String,
        error: String,
        ts: String = isoTS(0)
    ) -> [String: Any] {
        return [
            "type": "assistant",
            "timestamp": ts,
            "isApiErrorMessage": true,
            "error": error,
            "message": [
                "id": UUID().uuidString,
                "model": "<synthetic>",
                "role": "assistant",
                "content": [
                    ["type": "text", "text": text]
                ],
                "stop_reason": "stop_sequence",
                "stop_sequence": "",
                "type": "message"
            ]
        ]
    }

    /// Intermediate assistant text message — Claude Code writes these
    /// between tool calls with `stop_reason: null` (e.g. "let me check
    /// X..." narration before the next Bash/Edit). Used to verify our
    /// parser does NOT treat these as "turn ended".
    private static func assistantIntermediateText(
        _ text: String,
        ts: String = isoTS(0)
    ) -> [String: Any] {
        return [
            "type": "assistant",
            "timestamp": ts,
            "uuid": UUID().uuidString,
            "message": [
                "role": "assistant",
                "content": [
                    ["type": "text", "text": text]
                ],
                "stop_reason": NSNull()
            ]
        ]
    }

    private static func isoTS(_ offsetSeconds: TimeInterval) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: Date().addingTimeInterval(offsetSeconds))
    }

    // MARK: - Test cases

    static func allCases() -> [ParserTestCase] {
        var cases: [ParserTestCase] = []

        cases.append(ParserTestCase(
            "empty transcript",
            entries: [],
            expectedStatus: .running,
            note: "no user/assistant yet → default running"
        ))

        cases.append(ParserTestCase(
            "user prompt only",
            entries: [userText("你好", ts: isoTS(-10))],
            expectedStatus: .running,
            expectedSubtitleContains: "Thinking",
            note: "user message + no assistant response yet"
        ))

        cases.append(ParserTestCase(
            "assistant running a Bash tool",
            entries: [
                userText("run ls", ts: isoTS(-10)),
                assistantToolUse(
                    name: "Bash",
                    input: ["command": "ls -la"],
                    ts: isoTS(-2)
                )
            ],
            expectedStatus: .running,
            expectedSubtitleContains: "ls -la"
        ))

        cases.append(ParserTestCase(
            "tool_result after a Bash tool_use",
            entries: [
                userText("run ls", ts: isoTS(-10)),
                assistantToolUse(
                    name: "Bash",
                    input: ["command": "ls -la"],
                    id: "toolu_abc",
                    ts: isoTS(-5)
                ),
                userToolResult(toolUseId: "toolu_abc", ts: isoTS(-4))
            ],
            expectedStatus: .running,
            expectedSubtitleContains: "ls -la",
            note: "still running — tool finished but turn not yet ended"
        ))

        cases.append(ParserTestCase(
            "normal turn end with end_turn",
            entries: [
                userText("你好", ts: isoTS(-10)),
                assistantTextEndTurn("你好！有什么可以帮你的？", ts: isoTS(-5))
            ],
            expectedStatus: .justFinished,
            note: "standard case: text + stop_reason=end_turn"
        ))

        // The Claude Code bug we just fixed (codes session): final text
        // written with stop_reason=null, but the authoritative turn-end
        // signal is the trailing `system stop_hook_summary` entry.
        cases.append(ParserTestCase(
            "BUG FIX: trailing stop_hook_summary treats turn as finished",
            entries: [
                userText("nvm list", ts: isoTS(-60)),
                assistantToolUse(
                    name: "Bash",
                    input: ["command": "source ~/.nvm/nvm.sh && nvm list"],
                    id: "toolu_nvm",
                    ts: isoTS(-55)
                ),
                userToolResult(toolUseId: "toolu_nvm", ts: isoTS(-50)),
                assistantTextNullStop(
                    "已安装的 Node 版本:\n- v20.9.0\n- v24.13.0",
                    ts: isoTS(-45)
                ),
                systemStopHookSummary(ts: isoTS(-44))
            ],
            expectedStatus: .justFinished,
            note: "Claude Code sometimes writes final text with null stop_reason — rely on trailing stop_hook_summary"
        ))

        cases.append(ParserTestCase(
            "intermediate thinking should NOT be treated as finished",
            entries: [
                userText("hmm", ts: isoTS(-10)),
                assistantThinking(ts: isoTS(-5))
            ],
            expectedStatus: .running,
            note: "thinking-only block with null stop_reason → keep scanning, no text yet"
        ))

        // Regression: intermediate narration text between tool calls
        // MUST NOT trigger "turn finished". This was the bug in the
        // previous fix — Claude's mid-turn text was being mistaken for
        // the final response, playing the completion sound at every
        // message the user saw.
        cases.append(ParserTestCase(
            "REGRESSION: intermediate text between tool calls stays running",
            entries: [
                userText("analyze this", ts: isoTS(-30)),
                assistantIntermediateText(
                    "让我先看下这个文件",
                    ts: isoTS(-20)
                ),
                assistantToolUse(
                    name: "Read",
                    input: ["file_path": "/tmp/x.txt"],
                    id: "toolu_r",
                    ts: isoTS(-1)
                )
            ],
            expectedStatus: .running,
            expectedSubtitleContains: "Read",
            note: "Claude writes narration text with stop_reason=null between tool calls — must NOT be treated as finished without a trailing stop_hook_summary"
        ))

        // The stop_hook_summary must be at the TAIL to count. If there
        // are further user/assistant entries after it, the turn has
        // since resumed (or it was a subagent summary) and should be
        // ignored.
        cases.append(ParserTestCase(
            "stop_hook_summary followed by new user prompt → running",
            entries: [
                assistantTextEndTurn("done!", ts: isoTS(-60)),
                systemStopHookSummary(ts: isoTS(-55)),
                userText("another question", ts: isoTS(-5))
            ],
            expectedStatus: .running,
            expectedSubtitleContains: "Thinking",
            note: "new user message overrides the earlier stop_hook_summary"
        ))

        cases.append(ParserTestCase(
            "synthetic api error at tail becomes error",
            entries: [
                userText("continue", ts: isoTS(-20)),
                systemApiError(code: "UNKNOWN_CERTIFICATE_VERIFICATION_ERROR", ts: isoTS(-5)),
                assistantApiError(
                    "Your account does not have access to Claude Code. Please run /login.",
                    error: "authentication_failed",
                    ts: isoTS(-4)
                )
            ],
            expectedStatus: .error,
            expectedSubtitleContains: "/login",
            note: "Claude can end a turn with api_error + synthetic assistant error instead of stop_hook_summary"
        ))

        cases.append(ParserTestCase(
            "interrupted user message",
            entries: [
                userText("go", ts: isoTS(-20)),
                assistantToolUse(
                    name: "Bash",
                    input: ["command": "sleep 100"],
                    ts: isoTS(-15)
                ),
                userInterrupt(ts: isoTS(-10))
            ],
            expectedStatus: .idle,
            note: "user interrupt marker → .idle"
        ))

        cases.append(ParserTestCase(
            "sidechain end_turn does NOT leak into main session",
            entries: [
                userText("run sub", ts: isoTS(-5)),
                assistantToolUse(
                    name: "Bash",
                    input: ["command": "ls"],
                    ts: isoTS(-2)  // recent — avoid stale-tool_use permission heuristic
                ),
                // Subagent finishes its own turn
                sidechainAssistantEndTurn("sub done", ts: isoTS(-1))
            ],
            expectedStatus: .running,
            expectedSubtitleContains: "ls",
            note: "sidechain end_turn should be filtered — parent is still mid-tool"
        ))

        return cases
    }

    static func logicCases() -> [LogicTestCase] {
        let now = Date()

        return [
            LogicTestCase(
                "Codex desktop running state stays visible",
                note: "running/waiting should never depend on startup grace"
            ) {
                AgentManager.shouldShowDesktopCodexThread(
                    state: AgentManager.SessionState(status: .running),
                    threadUpdatedAt: nil,
                    now: now,
                    monitorStartedAt: now.addingTimeInterval(-60)
                )
            },
            LogicTestCase(
                "Codex desktop startup grace shows recently updated finished thread",
                note: "avoids a startup gap before the active rollout writes task_started"
            ) {
                AgentManager.shouldShowDesktopCodexThread(
                    state: AgentManager.SessionState(status: .justFinished),
                    threadUpdatedAt: now.addingTimeInterval(-3),
                    now: now,
                    monitorStartedAt: now.addingTimeInterval(-2)
                )
            },
            LogicTestCase(
                "Codex desktop recent finished thread survives startup grace",
                note: "the newest desktop thread should remain visible after completion"
            ) {
                AgentManager.shouldShowDesktopCodexThread(
                    state: AgentManager.SessionState(status: .justFinished),
                    threadUpdatedAt: now.addingTimeInterval(-3),
                    now: now,
                    monitorStartedAt: now.addingTimeInterval(-30)
                )
            },
            LogicTestCase(
                "Codex desktop old finished thread still stays visible",
                note: "the newest desktop thread should not disappear just because it has been finished for a while"
            ) {
                AgentManager.shouldShowDesktopCodexThread(
                    state: AgentManager.SessionState(status: .justFinished),
                    threadUpdatedAt: now.addingTimeInterval(-300),
                    now: now,
                    monitorStartedAt: now.addingTimeInterval(-30)
                )
            },
            LogicTestCase(
                "Codex desktop error thread also stays visible",
                note: "the newest desktop thread should keep showing an error state until replaced"
            ) {
                AgentManager.shouldShowDesktopCodexThread(
                    state: AgentManager.SessionState(status: .error),
                    threadUpdatedAt: now.addingTimeInterval(-600),
                    now: now,
                    monitorStartedAt: now.addingTimeInterval(-2)
                )
            },
            LogicTestCase(
                "Pending request older than the TTL is swept",
                note: "the sweeper must release the connection or the agent waits forever"
            ) {
                HookServer.expiredRequestIDs(
                    createdAt: ["stale": now.addingTimeInterval(-130)],
                    now: now,
                    ttl: 120
                ) == ["stale"]
            },
            LogicTestCase(
                "Pending request inside the TTL is left alone",
                note: "no false expiry while the user is still deciding"
            ) {
                HookServer.expiredRequestIDs(
                    createdAt: ["fresh": now.addingTimeInterval(-10)],
                    now: now,
                    ttl: 120
                ).isEmpty
            },
            LogicTestCase(
                "Event naming the same tool call retires that one card",
                note: "the only positive evidence: the call the card waits on really finished"
            ) {
                HookServer.eventCompletesPendingRequest(
                    eventToolUseId: "call_00_abc",
                    pendingToolUseId: "call_00_abc"
                )
            },
            LogicTestCase(
                "Event for a different tool call leaves the card alone",
                note: "parallel tool calls finish while a card is pending — this is the bug being fixed"
            ) {
                !HookServer.eventCompletesPendingRequest(
                    eventToolUseId: "call_00_other",
                    pendingToolUseId: "call_00_abc"
                )
            },
            LogicTestCase(
                "Event carrying no tool call id never retires a card",
                note: "Stop / UserPromptSubmit / Claude's PermissionRequest report no id at all"
            ) {
                !HookServer.eventCompletesPendingRequest(
                    eventToolUseId: nil,
                    pendingToolUseId: "call_00_abc"
                )
            },
            LogicTestCase(
                "Card without a tool call id is never retired by an event",
                note: "an id-less card can only be retired once the PreToolUse relay gives it one"
            ) {
                !HookServer.eventCompletesPendingRequest(
                    eventToolUseId: "call_00_abc",
                    pendingToolUseId: nil
                )
                    && !HookServer.eventCompletesPendingRequest(
                        eventToolUseId: "",
                        pendingToolUseId: ""
                    )
            },
            LogicTestCase(
                "Canonical input key ignores dictionary order",
                note: "PreToolUse and PermissionRequest are decoded independently; sorted keys make them comparable"
            ) {
                let a: [String: Any] = [
                    "command": "ls -la",
                    "timeout": 120,
                    "env": ["B": "2", "A": "1"],
                ]
                let b: [String: Any] = [
                    "env": ["A": "1", "B": "2"],
                    "timeout": 120,
                    "command": "ls -la",
                ]
                return HookServer.canonicalToolInputKey(a) == HookServer.canonicalToolInputKey(b)
                    && HookServer.canonicalToolInputKey(a) != nil
            },
            LogicTestCase(
                "A unique fresh PreToolUse call lends its id to the card",
                note: "the fix for 'answered in the terminal, card waits for TTL' — same session, tool and input"
            ) {
                HookServer.inheritedToolUseId(
                    from: [
                        RecentPreToolUse(
                            sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                            toolUseId: "toolu_abc", createdAt: now
                        )
                    ],
                    sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                    now: now
                ) == "toolu_abc"
            },
            LogicTestCase(
                "No PreToolUse record means no inherited id",
                note: "older installs without the PreToolUse hook fall back to the old TTL behaviour"
            ) {
                HookServer.inheritedToolUseId(
                    from: [],
                    sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                    now: now
                ) == nil
            },
            LogicTestCase(
                "A stale PreToolUse record is never adopted",
                note: "the same command minutes later must not inherit an old call's id"
            ) {
                HookServer.inheritedToolUseId(
                    from: [
                        RecentPreToolUse(
                            sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                            toolUseId: "toolu_old", createdAt: now.addingTimeInterval(-60)
                        )
                    ],
                    sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                    now: now
                ) == nil
            },
            LogicTestCase(
                "Two identical candidate calls are ambiguous and lend no id",
                note: "ADR 0006: no evidence is better than the wrong card — TTL handles it"
            ) {
                HookServer.inheritedToolUseId(
                    from: [
                        RecentPreToolUse(
                            sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                            toolUseId: "toolu_1", createdAt: now.addingTimeInterval(-2)
                        ),
                        RecentPreToolUse(
                            sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                            toolUseId: "toolu_2", createdAt: now.addingTimeInterval(-1)
                        ),
                    ],
                    sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                    now: now
                ) == nil
            },
            LogicTestCase(
                "A different session, tool or input never lends its id",
                note: "exact match only: one field off is a different call"
            ) {
                let record = RecentPreToolUse(
                    sessionId: "s1", toolName: "Bash", inputKey: "{\"command\":\"ls\"}",
                    toolUseId: "toolu_abc", createdAt: now
                )
                return HookServer.inheritedToolUseId(
                    from: [record], sessionId: "s2", toolName: "Bash",
                    inputKey: "{\"command\":\"ls\"}", now: now
                ) == nil
                    && HookServer.inheritedToolUseId(
                        from: [record], sessionId: "s1", toolName: "Read",
                        inputKey: "{\"command\":\"ls\"}", now: now
                    ) == nil
                    && HookServer.inheritedToolUseId(
                        from: [record], sessionId: "s1", toolName: "Bash",
                        inputKey: "{\"command\":\"pwd\"}", now: now
                    ) == nil
            },
            LogicTestCase(
                "A user statusLine is chained instead of replaced",
                note: "one statusLine slot: the wrapper must forward to the command it found"
            ) {
                HookInstaller.statusLineChainTarget(
                    existingCommand: "bash ~/.claude/statusline-command.sh",
                    savedChain: nil
                ) == "bash ~/.claude/statusline-command.sh"
            },
            LogicTestCase(
                "Reinstall restores the chain from the saved target",
                note: "createHookScripts overwrites the wrapper on every launch; the saved chain is what keeps the user's line alive"
            ) {
                HookInstaller.statusLineChainTarget(
                    existingCommand: "/Users/x/.coder-island/hooks/coder-island-statusline",
                    savedChain: "bash ~/.claude/statusline-command.sh\n"
                ) == "bash ~/.claude/statusline-command.sh"
            },
            LogicTestCase(
                "A newly configured user statusLine beats the saved chain",
                note: "editing statusLine while the app is installed must take effect on the next launch"
            ) {
                HookInstaller.statusLineChainTarget(
                    existingCommand: "node ~/status/new.js",
                    savedChain: "bash ~/.claude/statusline-command.sh"
                ) == "node ~/status/new.js"
            },
            LogicTestCase(
                "Ours without a saved chain means no chaining",
                note: "fresh install: the wrapper stays a pure rate-limit collector"
            ) {
                HookInstaller.statusLineChainTarget(
                    existingCommand: "/Users/x/.coder-island/hooks/coder-island-statusline",
                    savedChain: nil
                ) == nil
                    && HookInstaller.statusLineChainTarget(
                        existingCommand: nil,
                        savedChain: "   \n"
                    ) == nil
            },
            LogicTestCase(
                "Same request_key rebinds the card already on screen",
                note: "the CodeArts plugin retries an ask whose connection died; one ask must stay one card"
            ) {
                HookServer.rebindTarget(
                    forRequestKey: "92308-1700000000000-ab12cd34",
                    in: [
                        (id: "claude-card", dedupeKey: nil),
                        (id: "codearts-card", dedupeKey: "92308-1700000000000-ab12cd34"),
                    ]
                ) == "codearts-card"
            },
            LogicTestCase(
                "A different request_key is a new ask and draws its own card",
                note: "two asks of one tool call must never collapse into one card"
            ) {
                HookServer.rebindTarget(
                    forRequestKey: "92308-1700000009999-zz99yy88",
                    in: [(id: "codearts-card", dedupeKey: "92308-1700000000000-ab12cd34")]
                ) == nil
            },
            LogicTestCase(
                "An empty or missing key never matches anything",
                note: "Claude / CodeBuddy / Qoder and older plugins send no key — one connection, one card"
            ) {
                HookServer.rebindTarget(
                    forRequestKey: "",
                    in: [(id: "a", dedupeKey: nil), (id: "b", dedupeKey: "")]
                ) == nil
                    && HookServer.rebindTarget(
                        forRequestKey: nil,
                        in: [(id: "a", dedupeKey: nil), (id: "b", dedupeKey: "")]
                    ) == nil
            },
            LogicTestCase(
                "EAGAIN with budget left is not the end of the read",
                note: "the bug that dropped 375 CodeArts asks: a non-blocking recv returned EAGAIN before the plugin's write landed, and the loop read it as EOF"
            ) {
                HookServerSocket.readAction(n: -1, err: Int32(EAGAIN), expired: false)
                    == .keepWaiting
                    && HookServerSocket.readAction(n: -1, err: Int32(EWOULDBLOCK), expired: false)
                        == .keepWaiting
            },
            LogicTestCase(
                "EAGAIN after the read budget ends the connection",
                note: "a peer that connects and never writes must not pin a worker forever"
            ) {
                HookServerSocket.readAction(n: -1, err: Int32(EAGAIN), expired: true) == .finished
            },
            LogicTestCase(
                "EOF and a hard error both end the read",
                note: "n == 0 is the half-close the bash helpers really do send"
            ) {
                HookServerSocket.readAction(n: 0, err: 0, expired: false) == .finished
                    && HookServerSocket.readAction(n: -1, err: Int32(ECONNRESET), expired: false)
                        == .finished
            },
            LogicTestCase(
                "Bytes received accumulate whatever the budget says",
                note: "expired must not discard a chunk that just arrived"
            ) {
                HookServerSocket.readAction(n: 120, err: 0, expired: true) == .accumulate(120)
            },
            LogicTestCase(
                "/new in the same process retires the previous session's row",
                note: "three /new presses left four rows, one frozen at running (measured 2026-11-20)"
            ) {
                AgentManager.replacedCodeArtsSessionIds(
                    incoming: "ses_b",
                    pid: 15805,
                    owned: [(id: "ses_a", pid: 15805), (id: "ses_c", pid: 15805)]
                ) == ["ses_a", "ses_c"]
            },
            LogicTestCase(
                "Another CodeArts process keeps its own row",
                note: "two terminals, two CodeArts instances — each pid owns its row"
            ) {
                AgentManager.replacedCodeArtsSessionIds(
                    incoming: "ses_b",
                    pid: 15805,
                    owned: [(id: "ses_other", pid: 92308)]
                ).isEmpty
            },
            LogicTestCase(
                "A heartbeat for the tracked session removes nothing",
                note: "this runs on every announce; it must not drop the live row"
            ) {
                AgentManager.replacedCodeArtsSessionIds(
                    incoming: "ses_a",
                    pid: 15805,
                    owned: [(id: "ses_a", pid: 15805)]
                ).isEmpty
            },
            LogicTestCase(
                "CodeBuddy PreToolUse payload alone yields a question card",
                note: "measured 2026-10-21: tool_use_id + full questions array, so the transcript is no longer the source"
            ) {
                // Shape copied from ~/Library/Logs/CoderIsland/hook-payloads.log.
                let toolInput: [String: Any] = [
                    "questions": [[
                        "header": "测试题",
                        "question": "这是一个测试问题，选一个即可？",
                        "options": [
                            ["label": "选项一", "description": "第一个测试选项"],
                            ["label": "选项二", "description": "第二个测试选项"],
                        ],
                    ]]
                ]
                guard let fields = HookServer.questionFields(from: toolInput) else { return false }
                return fields.header == "测试题"
                    && fields.title == "[测试题] 这是一个测试问题，选一个即可？"
                    && fields.options.count == 2
                    && fields.options.first?.label == "选项一"
                    && !fields.multiSelect
            },
            LogicTestCase(
                "CodeArts question shape parses without descriptions",
                note: "drained from the 26.11.11 binary: options carry only {label}, so the card must not lose them"
            ) {
                let toolInput: [String: Any] = [
                    "questions": [[
                        "header": "方案",
                        "question": "是否认可上述 3 批次方案？",
                        "options": [["label": "y"], ["label": "n"]],
                    ]]
                ]
                guard let fields = HookServer.questionFields(from: toolInput) else { return false }
                return fields.options.count == 2
                    && fields.options.map(\.label) == ["y", "n"]
                    && fields.options.first?.description.isEmpty == true
            },
            LogicTestCase(
                "Tool input without a questions array is not a card",
                note: "every other PreToolUse payload reaches the same handler; it must not produce an empty card"
            ) {
                HookServer.questionFields(from: ["command": "ls"]) == nil
                    && HookServer.questionFields(from: ["questions": [[String: Any]]()]) == nil
            },
            LogicTestCase(
                "The last conversation a process reported wins",
                note: "after /clear only hooks know the new conversation; the session file keeps the old id"
            ) {
                AgentManager.conversationForPid(
                    83862,
                    owners: [
                        "before-clear": ConversationOwner(pid: 83862, lastSeen: 100),
                        "after-clear": ConversationOwner(pid: 83862, lastSeen: 200),
                    ]
                ) == "after-clear"
            },
            LogicTestCase(
                "Conversations reported by another process are ignored",
                note: "the row must never borrow a transcript another agent wrote — its unanswered question would follow forever"
            ) {
                AgentManager.conversationForPid(
                    83862,
                    owners: [
                        "dead-agents-conversation": ConversationOwner(pid: 5503, lastSeen: 200),
                    ]
                ) == nil
            },
            LogicTestCase(
                "No report yet keeps the session file's id",
                note: "an agent that started before this app must still get a row, from its own session file"
            ) {
                AgentManager.conversationForPid(83862, owners: [:]) == nil
            },
            LogicTestCase(
                "Settings write backs up the previous contents",
                note: "a broken write must always be recoverable"
            ) {
                withTempSettingsFile { url in
                    let v1 = Data(#"{"a":1}"#.utf8)
                    let v2 = Data(#"{"a":2}"#.utf8)
                    try? SettingsFileStore.writeValidatedJSON(v1, to: url)
                    try? SettingsFileStore.writeValidatedJSON(v2, to: url)
                    let backups = SettingsFileStore.backupURLs(for: url)
                    guard backups.count == 1,
                          let saved = try? Data(contentsOf: backups[0]) else { return false }
                    return saved == v1
                }
            },
            LogicTestCase(
                "Settings write rolls back invalid JSON",
                note: "settings.json must survive a truncated or corrupt write"
            ) {
                withTempSettingsFile { url in
                    let good = Data(#"{"a":1}"#.utf8)
                    try? SettingsFileStore.writeValidatedJSON(good, to: url)

                    var didThrow = false
                    do {
                        try SettingsFileStore.writeValidatedJSON(Data("{oops".utf8), to: url)
                    } catch {
                        didThrow = true
                    }

                    let onDisk = try? Data(contentsOf: url)
                    return didThrow && onDisk == good
                }
            },
            LogicTestCase(
                "Settings write skips unchanged contents",
                note: "launch-time reinstall must not churn a backup every run"
            ) {
                withTempSettingsFile { url in
                    let body = Data(#"{"a":1}"#.utf8)
                    try? SettingsFileStore.writeValidatedJSON(body, to: url)
                    let wroteAgain = try? SettingsFileStore.writeValidatedJSON(body, to: url)
                    return wroteAgain == false && SettingsFileStore.backupURLs(for: url).isEmpty
                }
            },
            LogicTestCase(
                "Deny reason is forwarded as the hook message",
                note: "the card promises 'tell Claude what to do differently', so the text must reach the CLI"
            ) {
                let json = HookServer.buildPermissionHookOutput(
                    decision: .deny,
                    suggestion: nil,
                    message: "use pnpm dlx instead"
                )
                return json.contains("use pnpm dlx instead")
                    && json.contains("\"behavior\":\"deny\"")
            },
            LogicTestCase(
                "Empty deny reason falls back to a fixed message",
                note: "Claude must always receive a non-empty reason"
            ) {
                let json = HookServer.buildPermissionHookOutput(
                    decision: .deny,
                    suggestion: nil,
                    message: "   "
                )
                return json.contains("Denied in Coder Island")
            },
            LogicTestCase(
                "TTY lookup normalizes bare ps output",
                note: "ps prints 'ttys003' without the /dev prefix"
            ) {
                AgentSession.normalizedTTYPath(fromPSOutput: "ttys003\n") == "/dev/ttys003"
            },
            LogicTestCase(
                "TTY lookup passes absolute paths through",
                note: "some ps builds already print the full device path"
            ) {
                AgentSession.normalizedTTYPath(fromPSOutput: "/dev/ttys009") == "/dev/ttys009"
            },
            LogicTestCase(
                "TTY lookup degrades when there is no controlling terminal",
                note: "must return nil instead of a bogus /dev/?? path, so the jump falls back to activating the app"
            ) {
                AgentSession.normalizedTTYPath(fromPSOutput: "??") == nil
                    && AgentSession.normalizedTTYPath(fromPSOutput: "   \n") == nil
            },
            LogicTestCase(
                "Hook session id is used as-is when a session row already has it",
                note: "the normal path — an exact id match must win even if the pid points elsewhere"
            ) {
                let resolved = AgentManager.resolveSessionIdentity(
                    hookId: "conv-new",
                    hookPid: 900,
                    liveIds: ["conv-new", "conv-old"],
                    sessionIdByPid: [900: "conv-old"]
                )
                return resolved == "conv-new"
            },
            LogicTestCase(
                "After /clear the pid re-attaches the event to the existing row",
                note: "the exact bug this change fixes: new conversation id, same process"
            ) {
                let resolved = AgentManager.resolveSessionIdentity(
                    hookId: "conv-after-clear",
                    hookPid: 900,
                    liveIds: ["conv-old"],
                    sessionIdByPid: [900: "conv-old"]
                )
                return resolved == "conv-old"
            },
            LogicTestCase(
                "Unknown session id without a pid stays untouched",
                note: "old launcher scripts send no pid; must keep the orphan-card behaviour, not guess"
            ) {
                let resolved = AgentManager.resolveSessionIdentity(
                    hookId: "conv-unknown",
                    hookPid: nil,
                    liveIds: ["conv-old"],
                    sessionIdByPid: [900: "conv-old"]
                )
                return resolved == "conv-unknown"
            },
            LogicTestCase(
                "Known pid mapping only applies to a pid we actually track",
                note: "a hook from some other process must not hijack a session"
            ) {
                let resolved = AgentManager.resolveSessionIdentity(
                    hookId: "conv-unknown",
                    hookPid: 12345,
                    liveIds: ["conv-old"],
                    sessionIdByPid: [900: "conv-old"]
                )
                return resolved == "conv-unknown"
            },
            LogicTestCase(
                "CodeArts answers go back as an answers array, not a hook decision",
                note: "the plugin POSTs this verbatim to /question/{id}/reply; the kernel wants a string array per question"
            ) {
                let json = HookServer.buildAskReplyBody(
                    origin: .codeArts,
                    originalToolInput: nil,
                    answer: "选项A"
                )
                return json == #"{"answers":[["选项A"]]}"#
            },
            LogicTestCase(
                "CodeArts never turns a blank pick into an answer",
                note: "red line 4 — an ending without a decision must reach the kernel as nothing at all"
            ) {
                HookServer.buildAskReplyBody(origin: .codeArts, originalToolInput: nil, answer: "") == "{}"
            },
            LogicTestCase(
                "Claude keeps its own hookSpecificOutput shape",
                note: "the same call site serves both platforms, so the branch has to stay visible"
            ) {
                let input: [String: Any] = ["questions": [["question": "q"]]]
                let json = HookServer.buildAskReplyBody(
                    origin: .claude,
                    originalToolInput: input,
                    answer: "A"
                )
                return json.contains("hookSpecificOutput") && !json.contains(#""answers":[[""#)
            },
            LogicTestCase(
                "× voids a CodeArts question and denies a Claude one",
                note: "docs/card-actions.md — the same button means opposite things per platform"
            ) {
                HookServer.buildAskCancelBody(origin: .codeArts) == "{}"
                    && HookServer.buildAskCancelBody(origin: .claude).contains("\"behavior\":\"deny\"")
            },
            LogicTestCase(
                "question-ca dispatches before EOF like permission-ca",
                note: "the plugin cannot read our reply after it half-closes, so both its actions are the early-dispatch pair"
            ) {
                let body = #"{"request_id":"que_1"}"#
                let question = Data("question-ca 4711\n\(body)".utf8)
                let permission = Data("permission-ca 4711\n\(body)".utf8)
                return HookServerSocket.hasCompleteDecisionRequest(question)
                    && HookServerSocket.hasCompleteDecisionRequest(permission)
            },
            LogicTestCase(
                "every other action still waits for EOF, and a half body waits too",
                note: "the Swift helpers rely on the original contract"
            ) {
                let event = Data("event-ca 4711\n{\"hook_event_name\":\"Stop\"}".utf8)
                let noBody = Data("question-ca 4711\n".utf8)
                let truncated = Data("question-ca 4711\n{\"request_id\":\"que".utf8)
                let noNewline = Data("question-ca 4711".utf8)
                return !HookServerSocket.hasCompleteDecisionRequest(event)
                    && !HookServerSocket.hasCompleteDecisionRequest(noBody)
                    && !HookServerSocket.hasCompleteDecisionRequest(truncated)
                    && !HookServerSocket.hasCompleteDecisionRequest(noNewline)
            },
            LogicTestCase(
                "Cancelling a question denies it instead of leaving it pending",
                note: "an empty reply keeps Claude waiting; a deny is the ESC-equivalent"
            ) {
                let json = HookServer.buildAskCancelHookOutput()
                return json.contains("\"behavior\":\"deny\"") && json.contains("cancelled the question")
            },
            LogicTestCase(
                "A multi-select answer survives as one joined string",
                note: "CodeBuddy joins arrays with ', ' itself, so the card sends the same shape"
            ) {
                let input: [String: Any] = ["questions": [["question": "pick one"]]]
                let json = HookServer.buildAskHookOutput(
                    originalToolInput: input,
                    answer: "简洁直接, 详细解释"
                )
                return json.contains("简洁直接, 详细解释")
                    && json.contains("\"behavior\":\"allow\"")
            },
            LogicTestCase(
                "CodeBuddy session file parses into a record",
                note: "~/.codebuddy/sessions/<pid>.json has the same shape as Claude's"
            ) {
                let json = #"{"pid":50418,"sessionId":"01a159a8-ce10-7b8c-b5e0-fdaac9d13b43","cwd":"/tmp/project","startedAt":1792505597401,"kind":"interactive"}"#
                guard let record = AgentManager.parseCodeBuddySession(Data(json.utf8)) else { return false }
                return record.pid == 50418
                    && record.sessionId == "01a159a8-ce10-7b8c-b5e0-fdaac9d13b43"
                    && record.cwd == "/tmp/project"
                    && record.startedAt == 1792505597401
            },
            LogicTestCase(
                "CodeBuddy session file rejects half-written records",
                note: "a file caught mid-write must not create a phantom row"
            ) {
                let missingId = Data(#"{"pid":1,"cwd":"/tmp"}"#.utf8)
                let missingCwd = Data(#"{"pid":1,"sessionId":"abc"}"#.utf8)
                let notJSON = Data("{oops".utf8)
                return AgentManager.parseCodeBuddySession(missingId) == nil
                    && AgentManager.parseCodeBuddySession(missingCwd) == nil
                    && AgentManager.parseCodeBuddySession(notJSON) == nil
            },
            LogicTestCase(
                "CodeBuddy headless runs are not listed as sessions",
                note: "`-p` runs write the same file but have no terminal and never prompt"
            ) {
                let headless = Data(#"{"pid":1,"sessionId":"abc","cwd":"/tmp","kind":"headless"}"#.utf8)
                let interactive = Data(#"{"pid":1,"sessionId":"abc","cwd":"/tmp","kind":"interactive"}"#.utf8)
                let noKind = Data(#"{"pid":1,"sessionId":"abc","cwd":"/tmp"}"#.utf8)
                return AgentManager.parseCodeBuddySession(headless) == nil
                    && AgentManager.parseCodeBuddySession(interactive) != nil
                    && AgentManager.parseCodeBuddySession(noKind) != nil
            },
            LogicTestCase(
                "CodeBuddy install keeps the user's own hooks",
                note: "the bark phone-notification hooks share the same file and must survive"
            ) {
                let barkCommand = "bash ~/.codebuddy/scripts/notify-phone.sh arm"
                let barkCancelCommand = "bash ~/.codebuddy/scripts/notify-phone.sh cancel"
                let hookEntry: [String: Any] = ["type": "command", "command": barkCommand]
                let barkEntry: [String: Any] = ["matcher": "", "hooks": [hookEntry]]
                let existing: [String: Any] = [
                    "Notification": [barkEntry],
                    "PreToolUse": [[
                        "matcher": "",
                        "hooks": [["type": "command", "command": barkCancelCommand] as [String: Any]],
                    ]],
                ]

                let merged = HookInstaller.mergingCodeBuddyHooks(
                    into: existing,
                    permissionCommand: "/x/coder-island-permission",
                    eventCommand: "/x/coder-island-event",
                    preToolUseCommand: "/x/coder-island-cb-event"
                )
                let notificationEntries = merged["Notification"] as? [[String: Any]] ?? []
                let preToolEntries = merged["PreToolUse"] as? [[String: Any]] ?? []
                let permissionEntries = merged["PermissionRequest"] as? [[String: Any]] ?? []
                let preserved = (notificationEntries.first?["hooks"] as? [[String: Any]])?
                    .first?["command"] as? String
                let preservedPreTool = (preToolEntries.first?["hooks"] as? [[String: Any]])?
                    .first?["command"] as? String
                let ourPreTool = preToolEntries.count == 2 ? preToolEntries[1] : nil
                let ourPreToolCommand = (ourPreTool?["hooks"] as? [[String: Any]])?
                    .first?["command"] as? String

                // Ours is added alongside theirs; the user's entries must stay
                // first and untouched — they share the same file.
                return notificationEntries.count == 2
                    && preserved == barkCommand
                    && preToolEntries.count == 2
                    && preservedPreTool == barkCancelCommand
                    && (ourPreTool?["matcher"] as? String) == "AskUserQuestion"
                    && ourPreToolCommand == "/x/coder-island-cb-event"
                    && permissionEntries.count == 1
                    && HookInstaller.isCoderIslandEntry(permissionEntries[0])
            },
            LogicTestCase(
                "CodeBuddy install is idempotent",
                note: "install() runs on every launch; entries must not accumulate"
            ) {
                let once = HookInstaller.mergingCodeBuddyHooks(
                    into: [:],
                    permissionCommand: "/x/coder-island-permission",
                    eventCommand: "/x/coder-island-event",
                    preToolUseCommand: "/x/coder-island-cb-event"
                )
                let twice = HookInstaller.mergingCodeBuddyHooks(
                    into: once,
                    permissionCommand: "/x/coder-island-permission",
                    eventCommand: "/x/coder-island-event",
                    preToolUseCommand: "/x/coder-island-cb-event"
                )
                let permissionCount = (twice["PermissionRequest"] as? [[String: Any]])?.count ?? -1
                let preToolCount = (twice["PreToolUse"] as? [[String: Any]])?.count ?? -1
                let eventCounts = HookInstaller.codebuddyEventHookNames.map {
                    (twice[$0] as? [[String: Any]])?.count ?? -1
                }
                return permissionCount == 1 && preToolCount == 1
                    && eventCounts.allSatisfy { $0 == 1 }
            },
            LogicTestCase(
                "ZCode install keeps the user's hooks and enables the runner",
                note: "config-file hooks are disabled by default; without enabled:true the entries would silently never run"
            ) {
                let userStopCommand = "bash ~/.zcode/scripts/my-own-stop.sh"
                let userStopEntry: [String: Any] = [
                    "hooks": [["type": "command", "command": userStopCommand] as [String: Any]]
                ]
                let existingHooks: [String: Any] = [
                    "events": ["Stop": [userStopEntry]]
                ]

                let merged = HookInstaller.mergingZcodeHooks(
                    into: existingHooks,
                    permissionCommand: "/x/coder-island-zc-permission",
                    eventCommand: "/x/coder-island-zc-event"
                )
                // enabled must be forced on; the user's Stop entry survives
                // alongside ours; every subscribed event exists.
                guard merged["enabled"] as? Bool == true else { return false }
                let events = merged["events"] as? [String: Any] ?? [:]
                let stopEntries = events["Stop"] as? [[String: Any]] ?? []
                let permissionEntries = events[HookInstaller.zcodePermissionEventName] as? [[String: Any]] ?? []
                let preservedStop = (stopEntries.first?["hooks"] as? [[String: Any]])?
                    .first?["command"] as? String
                let ourStop = stopEntries.count == 2 ? stopEntries[1] : nil
                let ourStopCommand = (ourStop?["hooks"] as? [[String: Any]])?
                    .first?["command"] as? String
                let lifecycleCounts = HookInstaller.zcodeEventHookNames
                    // "Stop" already carries the user's entry, so it must
                    // count 2 — asserted above via stopEntries. Everything
                    // else had no prior entry and must hold exactly ours.
                    .filter { $0 != "Stop" }
                    .map {
                    (events[$0] as? [[String: Any]])?.count ?? -1
                }
                return stopEntries.count == 2
                    && preservedStop == userStopCommand
                    && ourStopCommand == "/x/coder-island-zc-event"
                    && permissionEntries.count == 1
                    && HookInstaller.isCoderIslandEntry(permissionEntries[0])
                    && lifecycleCounts.allSatisfy { $0 == 1 }
            },
            LogicTestCase(
                "ZCode install is idempotent",
                note: "install() runs on every launch; entries must not accumulate"
            ) {
                let once = HookInstaller.mergingZcodeHooks(
                    into: [:],
                    permissionCommand: "/x/coder-island-zc-permission",
                    eventCommand: "/x/coder-island-zc-event"
                )
                let twice = HookInstaller.mergingZcodeHooks(
                    into: once,
                    permissionCommand: "/x/coder-island-zc-permission",
                    eventCommand: "/x/coder-island-zc-event"
                )
                let events = twice["events"] as? [String: Any] ?? [:]
                let permissionCount = (events[HookInstaller.zcodePermissionEventName] as? [[String: Any]])?.count ?? -1
                let lifecycleCounts = HookInstaller.zcodeEventHookNames.map {
                    (events[$0] as? [[String: Any]])?.count ?? -1
                }
                return permissionCount == 1 && lifecycleCounts.allSatisfy { $0 == 1 }
            },
            LogicTestCase(
                "Allow-always suggestion parses Claude's shape",
                note: "addRules + rules[] + localSettings"
            ) {
                let payload: [String: Any] = [
                    "permission_suggestions": [[
                        "type": "addRules",
                        "behavior": "allow",
                        "destination": "localSettings",
                        "rules": [["toolName": "Bash", "ruleContent": "command:curl"]]
                    ]]
                ]
                guard let s = HookServer.parseAllowSuggestion(from: payload),
                      let rule = s.rules.first else { return false }
                return s.destination == "localSettings"
                    && rule.toolName == "Bash"
                    && rule.ruleContent == "command:curl"
            },
            LogicTestCase(
                "Allow-always suggestion parses CodeBuddy's shape",
                note: "a single `rule` object and no `type`; must still map to addRules/session"
            ) {
                let payload: [String: Any] = [
                    "permission_suggestions": [[
                        "rule": ["toolName": "Bash"],
                        "behavior": "allow",
                        "destination": "session",
                        "label": "Allow Bash for this session"
                    ]]
                ]
                guard let s = HookServer.parseAllowSuggestion(from: payload),
                      let rule = s.rules.first else { return false }
                return s.destination == "session"
                    && rule.toolName == "Bash"
                    && rule.ruleContent.isEmpty
            },
            LogicTestCase(
                "CodeBuddy cards hide the allow-always row",
                note: "2.167.0 ignores updatedPermissions on the interactive path, so offering the button would promise something it can't do"
            ) {
                let claude = PermissionRequest(id: "1", sessionId: "s", toolName: "Bash",
                                               description: "", toolInput: [:], origin: .claude)
                let codebuddy = PermissionRequest(id: "2", sessionId: "s", toolName: "Bash",
                                                  description: "", toolInput: [:], origin: .codebuddy)
                return claude.canPersistRule && !codebuddy.canPersistRule
            },
            LogicTestCase(
                "Capability ceiling: hook platforms can notify, approve and jump",
                note: "Claude and CodeBuddy both return a decision from a hook, so all three apply"
            ) {
                let all: Set<AgentCapability> = [.notify, .approve, .jump]
                return AgentType.claudeCode.capabilities == all
                    && AgentType.codebuddy.capabilities == all
            },
            LogicTestCase(
                "Capability ceiling: Codex can notify and jump but never approve",
                note: "Codex state comes from JSONL polling — there is no channel to send a decision back"
            ) {
                let caps = AgentType.codex.capabilities
                return caps.contains(.notify)
                    && caps.contains(.jump)
                    && !caps.contains(.approve)
            },
            LogicTestCase(
                "Capability ceiling: Trae can notify and jump but never approve",
                note: "ADR 0004: IDE Agent mode never runs hooks, so there is no channel to send a decision"
            ) {
                let caps = AgentType.trae.capabilities
                return caps.contains(.notify)
                    && caps.contains(.jump)
                    && !caps.contains(.approve)
            },
            LogicTestCase(
                "Trae defaults follow the capability ceiling",
                note: "registration must not accidentally enable approve for Trae"
            ) {
                let defaults = AgentCapabilitySettings.defaultRegistrations
                return defaults["capability.trae.approve"] == false
                    && defaults["capability.trae.jump"] == true
            },
            LogicTestCase(
                "Capability ceiling: WorkBuddy can notify and jump but never approve",
                note: "ADR 0011: its question tool dispatches no hook, so there is no channel to send a decision back"
            ) {
                let caps = AgentType.workBuddy.capabilities
                let defaults = AgentCapabilitySettings.defaultRegistrations
                return caps == [.notify, .jump]
                    && defaults["capability.workbuddy.approve"] == false
                    && defaults["capability.workbuddy.jump"] == true
            },
            LogicTestCase(
                "Capability ceiling: DuMate can notify and jump but never approve",
                note: "its question lives in opencode's database and the answer never leaves the GUI"
            ) {
                let caps = AgentType.duMate.capabilities
                let defaults = AgentCapabilitySettings.defaultRegistrations
                return caps == [.notify, .jump]
                    && defaults["capability.dumate.approve"] == false
                    && defaults["capability.dumate.jump"] == true
            },
            LogicTestCase(
                "DuMate: a running question outranks the incomplete turn",
                note: "the assistant message stays incomplete while the GUI waits, so order matters"
            ) {
                let now = Date()
                let ms = now.timeIntervalSince1970 * 1000
                let questions = """
                [{"header":"插件通知测试","question":"选一项","options":[{"label":"A"},{"label":"B"}]},\
                {"header":"第二问","question":"另一个问题"}]
                """
                let rows = AgentManager.parseDuMateSnapshot(
                    questionRows: [[
                        "session_id": "ses_1",
                        "title": "会话标题",
                        "questions": questions,
                        "created": NSNumber(value: ms - 5000)
                    ]],
                    turnRows: [[
                        "session_id": "ses_1",
                        "title": "会话标题",
                        "completed": NSNull(),
                        "updated": NSNumber(value: ms - 4000)
                    ]],
                    launchedAt: now.addingTimeInterval(-3600),
                    now: now
                )
                guard rows.count == 1, let row = rows.first else { return false }
                return row.status == .waiting
                    && row.question == "选一项 (1 of 2)"
                    && row.header == "插件通知测试"
            },
            LogicTestCase(
                "DuMate: turn lifecycle from the assistant message",
                note: "no completed stamp = still running; a fresh one = just finished; a stale one = drop"
            ) {
                let now = Date()
                let ms = now.timeIntervalSince1970 * 1000
                func row(_ sessionId: String, completed: Any, ageSeconds: Double) -> [String: Any] {
                    [
                        "session_id": sessionId,
                        "title": sessionId,
                        "completed": completed,
                        "updated": NSNumber(value: ms - ageSeconds * 1000)
                    ]
                }
                let rows = AgentManager.parseDuMateSnapshot(
                    questionRows: [],
                    turnRows: [
                        row("ses_run", completed: NSNull(), ageSeconds: 2),
                        row("ses_fresh", completed: NSNumber(value: ms - 60_000), ageSeconds: 60),
                        row("ses_stale", completed: NSNumber(value: ms - 900_000), ageSeconds: 900)
                    ],
                    launchedAt: now.addingTimeInterval(-3600),
                    now: now
                )
                let byId = Dictionary(uniqueKeysWithValues: rows.map { ($0.sessionId, $0) })
                guard byId.count == 2 else { return false }
                return byId["ses_run"]?.status == .running
                    && byId["ses_fresh"]?.status == .justFinished
                    && byId["ses_fresh"]?.completionMarker?.hasPrefix("dumate-ses_fresh-") == true
                    && byId["ses_stale"] == nil
            },
            LogicTestCase(
                "Capability override narrows but never widens",
                note: "a stale or hand-edited defaults value must not grant approve on a platform that cannot answer"
            ) {
                return AgentCapabilitySettings.resolve(.approve, for: .codex, stored: true) == false
                    && AgentCapabilitySettings.resolve(.notify, for: .codex, stored: false) == false
                    && AgentCapabilitySettings.resolve(.notify, for: .codex, stored: nil) == true
            },
            LogicTestCase(
                "Auto mode rides on the same updatedPermissions channel",
                note: "claude 2.1.308 accepts {type:setMode, mode:auto, destination:session} on a PermissionRequest decision; session keeps it out of settings"
            ) {
                let json = HookServer.buildPermissionHookOutput(
                    decision: .allowAutoMode,
                    suggestion: nil,
                    origin: .claude
                )
                guard let data = json.data(using: .utf8),
                      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let specific = root["hookSpecificOutput"] as? [String: Any],
                      let decision = specific["decision"] as? [String: Any],
                      let updates = decision["updatedPermissions"] as? [[String: Any]],
                      let first = updates.first else { return false }
                return decision["behavior"] as? String == "allow"
                    && first["type"] as? String == "setMode"
                    && first["mode"] as? String == "auto"
                    && first["destination"] as? String == "session"
            },
            LogicTestCase(
                "Deny reason keeps its context on CodeBuddy only",
                note: "CodeBuddy replaces its default reason with ours, so a bare instruction looks like a tool failure"
            ) {
                let cb = HookServer.buildPermissionHookOutput(
                    decision: .deny,
                    suggestion: nil,
                    message: "run it without rtk",
                    origin: .codebuddy
                )
                let claude = HookServer.buildPermissionHookOutput(
                    decision: .deny,
                    suggestion: nil,
                    message: "run it without rtk",
                    origin: .claude
                )
                return cb.contains("The user denied this tool call")
                    && cb.contains("run it without rtk")
                    && !claude.contains("The user denied this tool call")
                    && claude.contains("\"message\":\"run it without rtk\"")
            },
            LogicTestCase(
                "Qoder install keeps the user's own hooks",
                note: "the plugin list already lives in the same settings file; only our entries may change"
            ) {
                let userCommand = "bash ~/.qoder-cn/hooks/notify-phone.sh arm"
                let existing: [String: Any] = [
                    "PreToolUse": [[
                        "matcher": "Bash",
                        "hooks": [["type": "command", "command": userCommand] as [String: Any]],
                    ]],
                ]

                let merged = HookInstaller.mergingQoderHooks(
                    into: existing,
                    permissionCommand: "/x/coder-island-qoder-permission",
                    eventCommand: "/x/coder-island-qoder-event"
                )
                let preToolEntries = merged["PreToolUse"] as? [[String: Any]] ?? []
                let permissionEntries = merged["PermissionRequest"] as? [[String: Any]] ?? []
                let preserved = (preToolEntries.first?["hooks"] as? [[String: Any]])?
                    .first?["command"] as? String

                // The user's matcher-shaped entry stays first and untouched;
                // our catch-all is appended after it. PermissionRequest gets a
                // single entry with no matcher — Qoder's matcher is an optional
                // tool-name regex, so omission is the documented catch-all.
                return preToolEntries.count == 2
                    && preserved == userCommand
                    && (preToolEntries[1]["matcher"] as? String) == "*"
                    && permissionEntries.count == 1
                    && permissionEntries[0]["matcher"] == nil
                    && HookInstaller.isCoderIslandEntry(permissionEntries[0])
            },
            LogicTestCase(
                "Qoder install is idempotent",
                note: "install() runs on every launch; entries must not accumulate"
            ) {
                let once = HookInstaller.mergingQoderHooks(
                    into: [:],
                    permissionCommand: "/x/coder-island-qoder-permission",
                    eventCommand: "/x/coder-island-qoder-event"
                )
                let twice = HookInstaller.mergingQoderHooks(
                    into: once,
                    permissionCommand: "/x/coder-island-qoder-permission",
                    eventCommand: "/x/coder-island-qoder-event"
                )
                let permissionCount = (twice["PermissionRequest"] as? [[String: Any]])?.count ?? -1
                let eventCounts = HookInstaller.qoderEventHookNames.map {
                    (twice[$0] as? [[String: Any]])?.count ?? -1
                }
                return permissionCount == 1 && eventCounts.allSatisfy { $0 == 1 }
            },
            LogicTestCase(
                "Qoder denial wording follows Claude's shape",
                note: "the hook protocol is Claude-compatible, so the reason is appended, not substituted"
            ) {
                let qoder = HookServer.buildPermissionHookOutput(
                    decision: .deny,
                    suggestion: nil,
                    message: "run it without rtk",
                    origin: .qoder
                )
                return !qoder.contains("The user denied this tool call")
                    && qoder.contains("\"message\":\"run it without rtk\"")
                    && qoder.contains("\"hookEventName\":\"PermissionRequest\"")
            }
        ]
    }

    /// Runs `body` against a throwaway settings file so the write-protection
    /// tests never touch the user's real configuration.
    private static func withTempSettingsFile(_ body: (URL) -> Bool) -> Bool {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ci-settings-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil else {
            return false
        }
        defer { try? FileManager.default.removeItem(at: dir) }
        return body(dir.appendingPathComponent("settings.json"))
    }

    // MARK: - Runner

    struct TestResult {
        let name: String
        let passed: Bool
        let expected: String
        let actual: String
        let note: String?
    }

    /// Run all parser test cases against a fresh AgentManager instance.
    /// Writes a detailed log and returns a short summary suitable for
    /// printing to the console or a dialog.
    @discardableResult
    static func runAll() -> String {
        let manager = AgentManager()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("coder-island-parser-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var results: [TestResult] = []
        for testCase in allCases() {
            let result = runOne(manager: manager, tempDir: tempDir, testCase: testCase)
            results.append(result)
        }
        for testCase in logicCases() {
            results.append(runLogicOne(testCase: testCase))
        }

        let passed = results.filter(\.passed).count
        let failed = results.count - passed
        let summary = "Parser tests: \(passed)/\(results.count) passed, \(failed) failed"

        writeReport(results: results, summary: summary)
        return summary
    }

    private static func runOne(
        manager: AgentManager,
        tempDir: URL,
        testCase: ParserTestCase
    ) -> TestResult {
        let fixtureURL = tempDir.appendingPathComponent("\(UUID().uuidString).jsonl")
        do {
            let lines = try testCase.entries.map { entry -> String in
                let data = try JSONSerialization.data(
                    withJSONObject: entry,
                    options: [.fragmentsAllowed]
                )
                guard let s = String(data: data, encoding: .utf8) else {
                    throw NSError(domain: "ParserTests", code: 0)
                }
                return s
            }
            let body = lines.joined(separator: "\n")
            try body.write(to: fixtureURL, atomically: true, encoding: .utf8)
        } catch {
            return TestResult(
                name: testCase.name,
                passed: false,
                expected: "<fixture encoded ok>",
                actual: "fixture encode error: \(error)",
                note: testCase.note
            )
        }

        let state = manager.parseLastMessage(from: fixtureURL)
        let actualDescription: String = {
            let sub = state.subtitle ?? "<nil>"
            return "status=\(state.status.rawValue) subtitle=\(sub)"
        }()

        var passed = state.status == testCase.expectedStatus
        if let needle = testCase.expectedSubtitleContains {
            if !(state.subtitle ?? "").contains(needle) {
                passed = false
            }
        }

        var expectedDescription = "status=\(testCase.expectedStatus.rawValue)"
        if let needle = testCase.expectedSubtitleContains {
            expectedDescription += " subtitle contains '\(needle)'"
        }

        return TestResult(
            name: testCase.name,
            passed: passed,
            expected: expectedDescription,
            actual: actualDescription,
            note: testCase.note
        )
    }

    private static func writeReport(results: [TestResult], summary: String) {
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/CoderIsland", isDirectory: true)
            .appendingPathComponent("parser-tests.log")
        try? FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var lines: [String] = []
        lines.append("=== ParserTests.runAll @ \(ISO8601DateFormatter().string(from: Date())) ===")
        lines.append(summary)
        lines.append("")
        for r in results {
            let icon = r.passed ? "✅" : "❌"
            lines.append("\(icon) \(r.name)")
            lines.append("    expected: \(r.expected)")
            lines.append("    actual:   \(r.actual)")
            if let note = r.note {
                lines.append("    note:     \(note)")
            }
        }
        lines.append("")
        let content = lines.joined(separator: "\n") + "\n"

        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            if let data = content.data(using: .utf8) {
                try? handle.write(contentsOf: data)
            }
        }
    }

    private static func runLogicOne(testCase: LogicTestCase) -> TestResult {
        let passed = testCase.run()
        return TestResult(
            name: testCase.name,
            passed: passed,
            expected: "logic helper returns true",
            actual: passed ? "logic helper returned true" : "logic helper returned false",
            note: testCase.note
        )
    }
}
