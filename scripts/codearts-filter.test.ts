// Regression fixtures for the CodeArts card-suppression verdict
// (CoderIsland/Resources/coder-island.ts `rulesetVerdict`).
//
// Run:  bun scripts/codearts-filter.test.ts
// (bun is a dev-time tool only — nothing here ships, see AGENTS §6.3.)
//
// Every fixture mirrors measured data from docs/codearts-card-volume.md:
//   G = the persisted always-store
//       ~/.codeartsdoer/cli-data/storage/permission/global.json (read 2026-11-20)
//   W = the vendored rule template the kernel appends to every ask ruleset
//       (drained from the CLI binary, 2026-11-20)
//   DENY = the sensitive-file rules baked into the binary
import { __test } from "../CoderIsland/Resources/coder-island.ts"

const {
  RULESET_DECIDED_PERMISSIONS,
  rulesetVerdict,
  extractStatusType,
  shouldRelayIdle,
  mayRetryRequest,
  questionRelay,
  questionAskMode,
  questionAnswersToPost,
  resolveSessionBinding,
} = __test

const G = [
  { permission: "bash", pattern: "echo *", action: "allow" },
  { permission: "bash", pattern: "grep *", action: "allow" },
  { permission: "bash", pattern: "head *", action: "allow" },
  { permission: "bash", pattern: "ls *", action: "allow" },
  { permission: "bash", pattern: "rtk *", action: "allow" },
  { permission: "websearch", pattern: "*", action: "allow" },
  { permission: "external_directory_write", pattern: "*", action: "ask" },
  { permission: "external_directory_read", pattern: "*", action: "allow" },
  { permission: "dotfile", pattern: "*", action: "ask" },
]

const W = [
  "read", "grep", "glob", "lsp", "codesearch", "browser", "edit", "write",
  "deleteFile", "webfetch", "todowrite", "skill", "task", "doom_loop",
  "external_directory",
].map((p) => ({ permission: p, pattern: "*", action: "allow" }))

const DENY = [
  { permission: "read", pattern: "*/passwd", action: "deny" },
  { permission: "read", pattern: "*.pem", action: "deny" },
]

const RULESET = [...G, ...W, ...DENY]

let failures = 0
function expect(name: string, actual: unknown, expected: unknown): void {
  const ok = JSON.stringify(actual) === JSON.stringify(expected)
  if (!ok) {
    failures += 1
    console.log(`FAIL ${name}: got ${JSON.stringify(actual)}, want ${JSON.stringify(expected)}`)
  } else {
    console.log(`ok   ${name}`)
  }
}

// ── verdict cases (measured shapes) ─────────────────────────────────────────

// Plain reads resolved to allow in the kernel log even while our card fired —
// the definition of a no-op card.
expect("deep read path → allow", rulesetVerdict(RULESET, "read", ["/Users/hezi/Workspace/IndependentProject/Agent/user-agents/RTK.md"]), "allow")
expect("glob tool → allow", rulesetVerdict(RULESET, "glob", ["/Users/hezi/Workspace/**/*.swift"]), "allow")
expect("grep tool → allow", rulesetVerdict(RULESET, "grep", ["*.md"]), "allow")
expect("webfetch → allow", rulesetVerdict(RULESET, "webfetch", ["https://example.com"]), "allow")
expect("todowrite → allow", rulesetVerdict(RULESET, "todowrite", ["*"]), "allow")
// The memory write fires as plain external_directory (measured 2026-11-19,
// diag 08:47:06Z) and the kernel allowed it (evaluated → allow).
expect("external_directory memory write → allow", rulesetVerdict(RULESET, "external_directory", ["/Users/hezi/.codeartsdoer/memory/-Users-hezi-Workspace-IndependentProject-Agent/MEMORY.md"]), "allow")
// The matched-rule shape from the kernel log, 2026-11-19 16:46:48.
expect("always-approved pattern still matches", rulesetVerdict(RULESET, "read", ["/Users/hezi/.codeartsdoer/skills/UserSkillStatus.txt"]), "allow")

// Real asks must never resolve to allow.
expect("external_directory_write stays a card", rulesetVerdict(RULESET, "external_directory_write", ["/tmp/codearts-rv3-b1/file"]), null)
expect("dotfile stays a card", rulesetVerdict(RULESET, "dotfile", ["/Users/hezi/.zshrc"]), null)
// Sensitive reads carry a deny rule — mixed verdict, keep the card.
expect("sensitive read (passwd) → null", rulesetVerdict(RULESET, "read", ["/etc/passwd"]), null)
expect("sensitive read (*.pem) → null", rulesetVerdict(RULESET, "read", ["/Users/hezi/key.pem"]), null)

// Degenerate inputs fall back to the card.
expect("missing ruleset → null", rulesetVerdict(undefined, "read", ["/a/b"]), null)
expect("empty ruleset → null", rulesetVerdict([], "read", ["/a/b"]), null)
expect("no patterns → null", rulesetVerdict(RULESET, "read", []), null)
expect("unknown permission → null", rulesetVerdict(RULESET, "some_future_tool", ["/a/b"]), null)
// Mixed ask+allow can flip with rule precedence — never act on it.
expect("ask+allow mix → null", rulesetVerdict([{ permission: "read", pattern: "*", action: "allow" }, { permission: "read", pattern: "/a/*", action: "ask" }], "read", ["/a/b"]), null)

// `*` crosses `/` (measured: a bare `*` rule matched deeply nested paths).
expect("bare * rule crosses separators", rulesetVerdict([{ permission: "read", pattern: "*", action: "allow" }], "read", ["/a/b/c/d"]), "allow")

// ── the allowlist guard ─────────────────────────────────────────────────────

// edit's ruleset verdict IS allow (W contains edit:*:allow), yet edit really
// asks — its gate is the separate apply-patch dialog. The verdict alone would
// wrongly suppress its card; the allowlist membership is what saves it.
expect("edit not in allowlist", RULESET_DECIDED_PERMISSIONS.has("edit"), false)
expect("edit verdict would be allow (guard required)", rulesetVerdict(RULESET, "edit", ["tmp/x.md"]), "allow")
expect("external_directory_write not in allowlist", RULESET_DECIDED_PERMISSIONS.has("external_directory_write"), false)
expect("bash not in allowlist", RULESET_DECIDED_PERMISSIONS.has("bash"), false)

// ── the real handler path ───────────────────────────────────────────────────
// Only the skip case may go through the hook: it returns before `request`,
// so no socket is touched and no card can appear. A non-skip case here would
// hit the real hook socket and draw a card on the user's screen.
const pluginNs = await import("../CoderIsland/Resources/coder-island.ts")

const hooks = await pluginNs.default.server({ directory: "/tmp/ci-card-volume-probe" })
const output = { status: "ask" }
const started = Date.now()
await hooks["permission.ask"](
  {
    sessionID: "ses_testfixture",
    permission: "read",
    patterns: ["/Users/hezi/Workspace/IndependentProject/Agent/user-agents/RTK.md"],
    always: ["*"],
    ruleset: RULESET,
  },
  output
)
expect("handler skip leaves output untouched", output, { status: "ask" })
if (Date.now() - started > 1000) {
  failures += 1
  console.log(`FAIL handler skip took ${Date.now() - started}ms — it must return before request()`)
} else {
  console.log("ok   handler skip returned without a round trip")
}

// ── session.status → session.idle translation (2026-11-20 fix) ──────────────
//
// The 26.11.11 kernel cascades `session.idle` from
// `session.status {type:"idle"}` (publish(Status) then, on idle,
// publish(Idle) — drained from the binary), but the standalone Idle event
// stopped reaching plugins (last arrival 2026-11-05, across a binary
// upgrade; busy keeps arriving). The plugin therefore translates the idle
// half of Status itself; these fixtures pin the decision core.

// The envelope shape the kernel hands the event hook (busy form measured in
// diag logs; the idle form differs only in status.type — same shape the
// kernel's own cascade reads).
expect(
  "extract status type: busy",
  extractStatusType({ status: { type: "busy" } }),
  "busy"
)
expect(
  "extract status type: idle",
  extractStatusType({ status: { type: "idle" } }),
  "idle"
)
expect("extract status type: missing → null", extractStatusType({}), null)
expect("extract status type: non-string → null", extractStatusType({ status: { type: 7 } }), null)

// The translation fires only for the tracked session's idle status.
expect(
  "tracked session idle → relay",
  shouldRelayIdle("ses_main", "ses_main", "idle"),
  true
)
// busy is the running half — never a turn end.
expect(
  "tracked session busy → no relay",
  shouldRelayIdle("ses_main", "ses_main", "busy"),
  false
)
// Child sessions (e.g. "Auto-Memory Extraction", parentID=ses_silent)
// publish their own status on the same bus; their idle must not end the
// main session's turn (AGENTS §7.1 item 26).
expect(
  "child session idle → no relay",
  shouldRelayIdle("ses_main", "ses_child", "idle"),
  false
)
expect(
  "untracked plugin (null session) → no relay",
  shouldRelayIdle(null, "ses_main", "idle"),
  false
)
expect(
  "status event without sessionID → no relay",
  shouldRelayIdle("ses_main", null, "idle"),
  false
)

// ── the retry policy behind the lost permission cards (2026-11-20) ─────────
//
// 375 asks died in transport — ECONNRESET / EPIPE from the accept queue
// filling while the serial hook queue lagged — and fell back to the CLI's own
// prompt, because the old rule refused to retry once the write had flushed.
// `request_key` plus the app-side rebind is what makes retrying safe, so
// these pin the new policy rather than the accident that made it survivable.

// A connection that died mid-flight is retried, whether or not the write got
// out: the app dedupes by key, so a retry rebinds the card it already drew.
expect(
  "transport death retries",
  mayRetryRequest({ value: null, retriable: true, attempt: 0, maxRetries: 2 }),
  true
)
expect(
  "last attempt gives up",
  mayRetryRequest({ value: null, retriable: true, attempt: 2, maxRetries: 2 }),
  false
)
// A timeout is final: the server almost certainly holds the card and waits for
// the user. Retrying here doubled a 100s stall into 200s (measured 2026-10-22).
expect(
  "timeout is final",
  mayRetryRequest({ value: null, retriable: false, attempt: 0, maxRetries: 2 }),
  false
)
// An answer parsed off the wire is an answer, not a transport failure.
expect(
  "reply is final",
  mayRetryRequest({ value: { status: "allow" }, retriable: true, attempt: 0, maxRetries: 2 }),
  false
)

// ── the question relay (batch 2, 2026-11-20) ───────────────────────────────
//
// CodeArts asks questions in its own TUI and publishes them on the bus. The
// shapes below are drained from the 26.11.11 binary: `question.asked` carries
// `{sessionID, id, questions:[{question, header, options:[{label}]}]}`, the
// answered/rejected halves name the same request as `requestID`.

expect(
  "question.asked relays the questions array",
  questionRelay("ses_main", "question.asked", {
    sessionID: "ses_main",
    id: "que_1",
    questions: [{ question: "是否认可上述 3 批次方案？", header: "方案", options: [{ label: "y" }, { label: "n" }] }],
  }),
  {
    hookEventName: "QuestionAsked",
    toolUseId: "que_1",
    questions: [{ question: "是否认可上述 3 批次方案？", header: "方案", options: [{ label: "y" }, { label: "n" }] }],
  }
)
// The card is retired by the exact request, so `.replied` must carry its id.
expect(
  "question.replied names the request it answers",
  questionRelay("ses_main", "question.replied", { sessionID: "ses_main", requestID: "que_1" }),
  { hookEventName: "QuestionAnswered", toolUseId: "que_1", questions: [] }
)
expect(
  "question.rejected closes the same card",
  questionRelay("ses_main", "question.rejected", { sessionID: "ses_main", requestID: "que_1" }),
  { hookEventName: "QuestionRejected", toolUseId: "que_1", questions: [] }
)
// Child sessions (Auto-Memory Extraction etc.) share the bus — item 26 again.
expect(
  "another session's question relays nothing",
  questionRelay("ses_main", "question.asked", { sessionID: "ses_child", id: "que_2", questions: [] }),
  null
)
expect(
  "plugin without a resolved session relays nothing",
  questionRelay(null, "question.asked", { sessionID: "ses_any", id: "que_3", questions: [] }),
  null
)
// An asked event with no id could never be retired, so it must not draw a card.
expect(
  "question.asked without id → null",
  questionRelay("ses_main", "question.asked", { sessionID: "ses_main", questions: [] }),
  null
)
expect(
  "unrelated bus event relays nothing",
  questionRelay("ses_main", "session.status", { sessionID: "ses_main", status: { type: "busy" } }),
  null
)

// ── which session the plugin follows (the /new bug, 2026-11-20) ────────────
//
// Measured: one CodeArts process published `session.created` twice (the tally
// in the heartbeat line), the second being the user's `/new`. The lock on the
// first meant every later question/busy/idle of the live session was filtered
// out and the notch stopped showing anything. Child sessions are created with
// `parentID:"ses_silent"` (drained from the binary), which is what separates
// the two cases.

expect(
  "first top-level create binds",
  resolveSessionBinding(null, "session.created", { info: { id: "ses_a" } }),
  "ses_a"
)
// `/new` — no parent, so the plugin must move to the live session.
expect(
  "top-level create after /new rebinds",
  resolveSessionBinding("ses_a", "session.created", { info: { id: "ses_b" } }),
  "ses_b"
)
// The shapes the binary actually produces for background work.
expect(
  "Auto-Memory child never takes over",
  resolveSessionBinding("ses_a", "session.created", {
    info: { id: "ses_child", parentID: "ses_silent", title: "Auto-Memory Extraction" },
  }),
  "ses_a"
)
expect(
  "Auto-Dream child never takes over",
  resolveSessionBinding("ses_a", "session.created", {
    info: { id: "ses_child2", parentID: "ses_silent", title: "Auto-Dream Consolidation" },
  }),
  "ses_a"
)
// A child's ordinary events must not move the binding either.
expect(
  "child session idle keeps the tracked session",
  resolveSessionBinding("ses_a", "session.idle", { sessionID: "ses_child" }),
  "ses_a"
)
// Attached mid-session: nothing tracked yet, so adopt whoever is talking.
expect(
  "untracked plugin adopts the live session",
  resolveSessionBinding(null, "message.updated", { sessionID: "ses_a" }),
  "ses_a"
)
expect(
  "event naming no session changes nothing",
  resolveSessionBinding("ses_a", "session.updated", {}),
  "ses_a"
)

// ── what may be answered from the card (batch 3, docs/adr/0019) ────────────
//
// `question-ca` is a held connection: the notch answers it or voids it, and the
// plugin turns a real answer into the kernel POST. The two decisions below are
// the whole safety surface — which asks are answerable at all, and when a body
// counts as an answer. Red line 4 says a card nobody answered must never become
// an approval, so every `{}`-shaped ending has to fall out as `null`.

expect("one question with an id is answerable", questionAskMode("que_1", [{ question: "q" }]), "answer")
// The card collects one answer at a time; a multi-question ask would be
// answered half and left the rest hanging in the TUI.
expect("two questions in one ask stay notify-only", questionAskMode("que_1", [{ question: "a" }, { question: "b" }]), "notify")
expect("an ask with no questions stays notify-only", questionAskMode("que_1", []), "notify")
// Without the id there is nothing to POST to, however few questions there are.
expect("no request id is never answerable", questionAskMode("", [{ question: "q" }]), "notify")

expect("a chosen label becomes answers", questionAnswersToPost({ answers: [["选项A"]] }), [["选项A"]])
// Multi-select arrives as several labels in the one question's array.
expect("several labels stay one question's answer", questionAnswersToPost({ answers: [["a", "b"]] }), [["a", "b"]])
expect("no body is not an answer", questionAnswersToPost(null), null)
// `{}` is what the app writes for `×`, TTL, notify disabled and an unparseable
// ask — "no decision" in every case.
expect("empty object is not an answer", questionAnswersToPost({}), null)
expect("empty answers array is not an answer", questionAnswersToPost({ answers: [] }), null)
expect("empty selection is not an answer", questionAnswersToPost({ answers: [[]] }), null)
expect("empty string is not an answer", questionAnswersToPost({ answers: [[""]] }), null)
// The kernel's own validation: `answers must be strings, e.g. [["option1"]]`.
expect("non-string entries are not an answer", questionAnswersToPost({ answers: [[1]] }), null)
// Two questions would mean we answered the wrong one — deliver neither.
expect("answers for two questions are refused", questionAnswersToPost({ answers: [["a"], ["b"]] }), null)

console.log(failures === 0 ? "\nall fixtures passed" : `\n${failures} fixture(s) FAILED`)
process.exit(failures === 0 ? 0 : 1)
