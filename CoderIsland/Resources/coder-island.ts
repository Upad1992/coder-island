// Coder Island plugin for CodeArts.
//
// Installed at ~/.codeartsdoer/plugins/coder-island.ts. CodeArts is a fork of
// opencode and loads external plugins from that directory at startup.
//
// The plugin does four things: announce the session so Coder Island can show
// a row for it, relay "this turn ended", suppress permission cards that
// the kernel is about to allow on its own (see docs/codearts-card-volume.md —
// measured 2026-11-20: the hook fires BEFORE the kernel evaluates its ruleset,
// so every ruleset-allowed read/glob/… used to draw a no-op card), and carry
// the kernel's questions to the notch — answering one there is delivered back
// through this process, because nothing else can reach it
// (docs/codearts-question-answer-entry.md, docs/adr/0019).
//
// Hard rule (AGENTS.md §7.1 item 20): nothing here may await indefinitely.
// `permission.ask` is awaited serially by the kernel, so a hung handler wedges
// the whole tool call, and the plugin has no built-in timeout the way a hook
// script does. Every send is bounded by SEND_ATTEMPTS × SOCKET_TIMEOUT_MS plus
// the retry delays (3 × 5s + 0.8s ≈ 15.8s at worst).

import { connect } from "node:net"
import { homedir } from "node:os"
import { join } from "node:path"
import { appendFileSync } from "node:fs"

const SOCKET_PATH = join(homedir(), ".coder-island", "hook.sock")
const HEARTBEAT_MS = 10000
const SOCKET_TIMEOUT_MS = 5000
/// TEMPORARY: diagnostics while the heartbeat is being proven. Remove once the
/// row shows up reliably.
const DIAG_LOG = "/tmp/coder-island-codearts.log"

let sessionId: string | null = null
let directory = ""
let lastAnnounceAt = 0
let beats = 0

/// TEMPORARY (same batch as the heartbeat diagnostics): a per-type tally of
/// every bus event the kernel hands us, dumped once per heartbeat. The
/// 2026-11-20 idle investigation could not tell from existing logs which
/// event types still reach plugins in 26.11.11 — this answers it in one
/// real session.
const eventCounts: Record<string, number> = {}

function diag(msg: string): void {
  try {
    appendFileSync(DIAG_LOG, `${new Date().toISOString()} ${msg}\n`)
  } catch {
    // Never let logging break the plugin.
  }
}

function extractSessionId(properties: any): string | null {
  if (!properties) return null
  if (typeof properties.sessionID === "string") return properties.sessionID
  // `session.created` carries the session object one level down.
  const info = properties.info
  if (info && typeof info.id === "string") return info.id
  return null
}

/// The status shape the kernel publishes on the bus. Extracted from the
/// envelope `session.status` carries, so the translate + relay paths in the
/// event hook can be exercised against fixtures without a kernel.
function extractStatusType(properties: any): string | null {
  const type = properties?.status?.type
  return typeof type === "string" ? type : null
}

/// Decision core for the session.status → session.idle translation.
/// Pure, so it can be fixture-tested like rulesetVerdict.
///
/// Measured 2026-11-20 (26.11.11 binary): the kernel cascades
/// `session.idle` from `session.status {type:"idle"}` (`publish(Status)`
/// then `if (n.type === "idle") publish(Idle)`), but that Idle event never
/// reached the plugin — while Status itself does (28 busy relays/session,
/// and busy is the other value of the same enum `["busy","idle"]`). When the
/// plugin sees the tracked session's status go idle, the turn is over, and
/// the translation below feeds the existing "Stop"/"session.idle" handling
/// in AgentManager unchanged.
function shouldRelayIdle(
  trackedSessionId: string | null,
  eventSessionId: string | null,
  statusType: string | null
): boolean {
  return (
    trackedSessionId !== null &&
    eventSessionId === trackedSessionId &&
    statusType === "idle"
  )
}

/// Which session the plugin should follow, after one bus event.
///
/// Two kinds of new session arrive on the same process' bus and they must be
/// treated oppositely:
///   - a CHILD session, created by the kernel for background work. Drained
///     from the 26.11.11 binary: `.create({parentID:"ses_silent",
///     title:"Auto-Memory Extraction"})` and the same shape for
///     "Auto-Dream Consolidation". It must never take over — that is
///     AGENTS §7.1 item 26.
///   - a TOP-LEVEL session, which in one running process means the user typed
///     `/new`. Measured 2026-11-20: the plugin stayed locked to the pre-`/new`
///     id, so every question, busy and idle of the live session was filtered
///     out by the sessionID checks and the notch went deaf.
/// So: re-bind on a parentless `session.created`, never on anything with a
/// parent, and adopt whatever session is talking when nothing is tracked yet.
///
/// Pure, so the rule is fixture-tested without a kernel.
function resolveSessionBinding(
  tracked: string | null,
  type: string,
  properties: any
): string | null {
  const id = extractSessionId(properties)
  if (!id) return tracked
  const parentID = properties?.info?.parentID
  if (typeof parentID === "string" && parentID.length > 0) return tracked
  if (type === "session.created") return id
  return tracked ?? id
}

/// What the app needs to draw or retire a question card, from one bus event.
///
/// CodeArts asks questions inside its own TUI and publishes them on the bus as
/// `question.asked` / `.replied` / `.rejected` (measured 2026-11-20: 9 asked and
/// 9 replied in one session, and the plugin relayed none of them — that is why
/// an in-TUI question never reached the notch). Only this process can answer
/// them: `ctx.serverUrl` opens no listener, so the answer goes out through
/// `client._client.post` here and nowhere else (AGENTS §7.1 items 31–32).
/// A single question is answerable from the card; anything wider degrades to
/// notify + jump, the shape CodeBuddy questions use.
///
/// Pure, so the mapping is fixture-tested without a kernel. Child sessions
/// share the bus (AGENTS §7.1 item 26), so a question from any session other
/// than the tracked one relays nothing.
function questionRelay(
  trackedSessionId: string | null,
  type: string,
  properties: any
): { hookEventName: string; toolUseId: string; questions: any[] } | null {
  if (!trackedSessionId) return null
  if (properties?.sessionID !== trackedSessionId) return null
  switch (type) {
    case "question.asked": {
      const id = typeof properties?.id === "string" ? properties.id : ""
      if (!id) return null
      return {
        hookEventName: "QuestionAsked",
        toolUseId: id,
        questions: Array.isArray(properties?.questions) ? properties.questions : [],
      }
    }
    case "question.replied":
    case "question.rejected": {
      // The answered/rejected half names the request as `requestID`, not `id`.
      const id = typeof properties?.requestID === "string" ? properties.requestID : ""
      if (!id) return null
      return {
        hookEventName: type === "question.replied" ? "QuestionAnswered" : "QuestionRejected",
        toolUseId: id,
        questions: [],
      }
    }
    default:
      return null
  }
}

/// How long the plugin holds a question card's connection open waiting for the
/// notch. Chosen to exceed the app's own card TTL (default 120s, configurable up
/// to 300s): the app always decides first — answer, void, or expire — and a
/// click that arrived after we hung up would be silently lost. Waiting long is
/// affordable because the kernel does not await this hook (that is why every
/// relay here is fire-and-forget); the bound is what stops a dead app from
/// leaking a socket (AGENTS §7.1 item 20).
const QUESTION_WAIT_MS = 330000

/// How long the POST that delivers the answer may take, bounded for the same
/// reason as every other await in this plugin.
const QUESTION_POST_TIMEOUT_MS = 5000

/// What to do with one `question.asked`. Pure so the rule is fixture-tested
/// without a kernel:
///   "answer" — exactly one question and a request id: the card can collect a
///              choice and the plugin can deliver it (docs/adr/0019).
///   "notify" — several questions in one ask, or no id. The card answers one
///              question at a time, so this stays the read-only notice + jump
///              that batch 2 shipped.
function questionAskMode(requestId: string, questions: any[]): "answer" | "notify" {
  if (!requestId) return "notify"
  return questions.length === 1 ? "answer" : "notify"
}

/// The `answers` payload to deliver, or null when nothing may be sent.
///
/// Strict on purpose: `{}` is what the app writes for **every** non-answer
/// ending — void (`×`), TTL, notify disabled, an ask it could not parse — and
/// "no decision" must never turn into an answer (AGENTS §6.4). The kernel also
/// accepts nothing else; its own validation text is
/// `answers must be strings, e.g. [["option1"]]`.
function questionAnswersToPost(reply: any): string[][] | null {
  const answers = reply?.answers
  if (!Array.isArray(answers) || answers.length !== 1) return null
  const picked = answers[0]
  if (!Array.isArray(picked) || picked.length === 0) return null
  if (!picked.every((one: any) => typeof one === "string" && one.length > 0)) return null
  return [picked.slice()]
}

/// Deliver the answer through the call shape the kernel's own generated client
/// uses. Measured 2026-11-20: `ctx.client` has no `question` namespace (AGENTS
/// §7.1 item 31), but `client._client.post` reaches the route — and only from
/// inside this process, since nothing listens on `ctx.serverUrl` (item 32).
function postQuestionAnswer(
  client: any,
  requestID: string,
  answers: string[][]
): Promise<void> {
  const started = Date.now()
  if (typeof client?._client?.post !== "function") {
    diag(`question.reply skipped no-post-method id=${requestID} answers=${answers.length}`)
    return Promise.resolve()
  }
  let timer: any
  const timedOut = { questionPostTimeout: true }
  const bounded = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(timedOut), QUESTION_POST_TIMEOUT_MS)
    if (typeof timer?.unref === "function") timer.unref()
  })
  return Promise.race([
    Promise.resolve().then(() =>
      client._client.post({
        url: "/question/{requestID}/reply",
        path: { requestID },
        body: { answers },
        headers: { "Content-Type": "application/json" },
        query: { directory },
      })
    ),
    bounded,
  ])
    .then((result: any) => {
      const error = result?.error ?? result?.data?.error
      diag(
        `question.reply ok id=${requestID} in ${Date.now() - started}ms ` +
          `answers=${JSON.stringify(answers)}` +
          (error ? ` kernelError=${String(JSON.stringify(error)).slice(0, 300)}` : "")
      )
    })
    .catch((e: any) => {
      diag(
        `question.reply ${e?.questionPostTimeout ? "timeout" : "threw"} ` +
          `id=${requestID} in ${Date.now() - started}ms answers=${JSON.stringify(answers)}` +
          (e?.questionPostTimeout ? "" : ` err=${String(e?.message ?? e).slice(0, 300)}`)
      )
    })
    .finally(() => {
      try {
        clearTimeout(timer)
      } catch {
        // Already fired.
      }
    })
}

// Wire format is "<ACTION> <pid>\n<JSON payload>" followed by a half-close:
// the server only dispatches a connection once it has seen EOF. It answers
// every action with a JSON body *after* the request reached its handler, so a
// reply — not `close` — is what proves delivery.
const SEND_ATTEMPTS = 3
const RETRY_DELAY_MS = [200, 600]

function send(
  action: string,
  payload: Record<string, unknown>,
  attempt = 0
): Promise<boolean> {
  return new Promise((resolve) => {
    let settled = false
    let acknowledged = false
    let socket: ReturnType<typeof connect> | null = null

    const settle = (ok: boolean, detail: string) => {
      if (settled) return
      settled = true
      try {
        socket?.destroy()
      } catch {
        // Already gone.
      }
      if (!ok && attempt + 1 < SEND_ATTEMPTS) {
        const delay = RETRY_DELAY_MS[attempt] ?? 600
        diag(`send ${action} retry ${attempt + 1} in ${delay}ms ${detail.trim()}`)
        setTimeout(() => {
          void send(action, payload, attempt + 1).then(resolve)
        }, delay)
        return
      }
      diag(`send ${action} -> ${ok ? "ok" : "fail"} attempt=${attempt} ${detail}`)
      resolve(ok)
    }

    try {
      // `allowHalfOpen` is mandatory, not a nicety. The server dispatches only
      // after it has seen EOF, so we must half-close to be served at all — and
      // with Node's default (`allowHalfOpen: false`) closing the writable side
      // tears down the readable one too, so the server's reply lands on a dead
      // socket (measured 2026-10-22: client got EPIPE, server logged
      // `send-failed … errno=32 sent=0/2`). With it set, the reply arrives.
      socket = connect({ path: SOCKET_PATH, allowHalfOpen: true })
      socket.setTimeout(SOCKET_TIMEOUT_MS)
      socket.on("connect", () => {
        const line = `${action} ${process.pid}`
        socket!.write(line + "\n" + JSON.stringify(payload), () => socket!.end())
      })
      // The server answers only after the request reached its handler, so a
      // reply is the strongest signal available — it just is not available
      // reliably in this runtime. Record it when it shows up; the log line
      // then says `acked` (delivered) or `written` (sent, unconfirmed).
      socket.on("data", () => {
        acknowledged = true
      })
      socket.on("timeout", () => settle(false, "timeout"))
      socket.on("error", (e: any) => settle(false, `${e?.code ?? ""} ${e?.message ?? ""}`))
      // A clean close proves the request was written, not that the app
      // processed it: this runtime usually cannot see the reply to a
      // half-closed socket (measured 2026-10-22 — 2/10 here, 10/10 from a
      // Python client against the same server, so the server side is fine).
      // Record which of the two happened, but never retry merely because the
      // ack is missing: that would triple traffic on a working channel.
      socket.on("close", () => settle(true, acknowledged ? "acked" : "written"))
    } catch (e: any) {
      settle(false, `throw ${e?.message ?? ""}`)
    }
  })
}

/// How long CodeArts waits for the notch before it gives up and shows its own
/// prompt. Chosen by the user, not derived: 100s is long enough to notice a
/// card while busy elsewhere, short enough that a wedged tool call recovers.
const PERMISSION_WAIT_MS = 100000

/// Retries for a round trip whose first attempt never reached the server.
/// Measured 2026-10-22: two of three attempts died during the write (EPIPE in
/// 1–3ms, RST from the listener) and the app never saw them at all.
const REQUEST_RETRIES = 2

/// A request that has not even been written within this window is abandoned
/// and retried: the socket runtime here sometimes accepts a connection and
/// then never fires `connect`.
const HANDSHAKE_TIMEOUT_MS = 2000

/// Retry policy for a round trip. Only an attempt that died in transport
/// without a parsed reply may be repeated; a timeout is final (the server
/// almost certainly holds the card and waits for the user), and a parsed body
/// is an answer.
///
/// The rule used to be stricter — never retry once the write had flushed —
/// because a retry could draw a second card. That is why 375 asks were
/// abandoned on ECONNRESET/EPIPE on the way to a TUI prompt (measured
/// 2026-11-20). `request_key` plus the app-side rebind makes the retry safe.
function mayRetryRequest(o: {
  value: any | null
  retriable: boolean
  attempt: number
  maxRetries: number
}): boolean {
  return o.value === null && o.retriable && o.attempt < o.maxRetries
}

/// A round trip that must carry an answer back. Unlike `send`, this one cannot
/// half-close: the server would have nobody left to reply to (measured — a
/// Node client reads our reply 0–2 times in 10 after `end()`, while a Python
/// client gets 10 of 10). So the connection stays open and the server answers
/// as soon as the body is complete (`HookServerSocket` dispatches early for
/// this one action only).
function request(
  action: string,
  payload: Record<string, unknown>,
  timeoutMs: number,
  attempt = 0
): Promise<any | null> {
  return new Promise((resolve) => {
    let settled = false
    let buffer = ""
    let socket: ReturnType<typeof connect> | null = null
    // Whether the write reached the kernel buffer. Kept only for the retry
    // log line: it says how far the attempt got, not whether it may repeat.
    let reachedServer = false

    const done = (value: any | null, detail: string, retriable = false) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      clearTimeout(handshake)
      try {
        socket?.destroy()
      } catch {
        // Already gone.
      }
      if (mayRetryRequest({ value, retriable, attempt, maxRetries: REQUEST_RETRIES })) {
        const delay = RETRY_DELAY_MS[attempt] ?? 600
        diag(
          `request ${action} retry ${attempt + 1} in ${delay}ms ${detail}` +
            ` wrote=${reachedServer} key=${String(payload["request_key"] ?? "")}`
        )
        setTimeout(() => {
          void request(action, payload, timeoutMs, attempt + 1).then(resolve)
        }, delay)
        return
      }
      resolve(value)
    }

    // A timeout is final: the server almost certainly has the request and is
    // waiting for the user. Retrying here is what turned a 100s stall into
    // 200s on 2026-10-22.
    const timer = setTimeout(() => {
      diag(`request ${action} -> timeout after ${timeoutMs}ms`)
      done(null, "timeout")
    }, timeoutMs)

    // The socket runtime in CodeArts sometimes accepts a connection and then
    // never emits `connect`, so nothing is ever written and the app sits in
    // recv until we give up (measured 2026-10-22, one of three attempts).
    const handshake = setTimeout(() => {
      if (settled || reachedServer) return
      diag(`request ${action} -> no handshake in ${HANDSHAKE_TIMEOUT_MS}ms`)
      done(null, "no-handshake", true)
    }, HANDSHAKE_TIMEOUT_MS)

    try {
      socket = connect({ path: SOCKET_PATH, allowHalfOpen: true })
      socket.on("connect", () => {
        socket!.write(`${action} ${process.pid}\n` + JSON.stringify(payload), () => {
          reachedServer = true
        })
      })
      socket.on("data", (chunk) => {
        buffer += chunk.toString()
        try {
          done(JSON.parse(buffer), "replied")
        } catch {
          // Body not complete yet — keep reading.
        }
      })
      socket.on("error", (e: any) => {
        diag(`request ${action} -> fail ${e?.code ?? ""}`)
        done(null, e?.code ?? "error", true)
      })
      socket.on("close", () => done(null, "close", true))
    } catch (e: any) {
      diag(`request ${action} -> throw ${e?.message ?? ""}`)
      done(null, "throw", true)
    }
  })
}

/// Throttled so a burst of `message.part.delta` cannot turn into a burst of
/// connections. The heartbeat passes `force` to punch through the throttle.
async function announce(force = false): Promise<void> {
  if (!sessionId) return
  const now = Date.now()
  if (!force && now - lastAnnounceAt < 3000) return
  lastAnnounceAt = now
  await send("session-ca", { session_id: sessionId, cwd: directory })
}

diag(`eval pid=${process.pid}`)

/// ── Card suppression for asks the kernel decides on its own ────────────────
///
/// Measured 2026-11-20 (docs/codearts-card-volume.md): the kernel's
/// `transformPermissionService` wrapper triggers the `permission.ask` hook
/// BEFORE it evaluates its ruleset, and that ruleset already contains
/// `allow` rules for the plain read-style permissions (the vendored template
/// plus the persisted "always" store). For those, the TUI never asks — the
/// card we drew was a no-op that blocked the tool call for nothing. The
/// kernel log pairs with ours 1:1: hook at 09:34:16.411Z, `evaluated →
/// action=allow` at .412.
///
/// This list is the measured no-op set only. `edit` is deliberately absent:
/// its ruleset verdict is also `allow`, but its real gate is the separate
/// apply-patch dialog, so its card is a genuine decision point.
/// `external_directory_write` / `dotfile` stay carded too — their ruleset
/// verdict is `ask` and the TUI really pops (`"asking"` lines in the kernel
/// log).
const RULESET_DECIDED_PERMISSIONS: ReadonlySet<string> = new Set([
  "read",
  "glob",
  "grep",
  "list",
  "lsp",
  "codesearch",
  "webfetch",
  "websearch",
  "todowrite",
  "doom_loop",
  "task",
  "external_directory",
  "external_directory_read",
])

/// The kernel's rule matcher treats `*` as crossing `/` (measured: a bare
/// `*` rule matched deeply nested paths, and `…/skills/*` matched a file
/// directly inside), so a plain "replace `*` with `.*`" translation is the
/// faithful mirror, not a path-aware glob.
function globToRegExp(pattern: string): RegExp {
  const escaped = pattern
    .split("*")
    .map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"))
    .join(".*")
  return new RegExp("^" + escaped + "$")
}

/// Resolve the ruleset the kernel attaches to the hook input for one ask.
///
/// Returns `"allow"` only when every pattern matches an `allow` rule and
/// nothing else — no `ask`, no `deny`, no unknown action. That is the one
/// verdict that comes out the same under every rule precedence the kernel
/// could plausibly apply (first-match, last-match, deny-priority), so it is
/// the only one we may act on. Anything mixed or unknown returns `null` and
/// the card is drawn as before.
///
/// Red line (AGENTS §6.4) is safe by construction: a skip never touches
/// `output.status` — it stays `{status:"ask"}` and the kernel's own
/// evaluation is the only thing that allows the tool call. A wrongly skipped
/// ask degrades to the TUI prompt, never to a silent approval.
function rulesetVerdict(
  ruleset: unknown,
  permission: string,
  patterns: string[]
): "allow" | null {
  if (!Array.isArray(ruleset) || ruleset.length === 0) return null
  if (patterns.length === 0) return null
  for (const target of patterns) {
    let sawAllow = false
    let sawOther = false
    for (const rule of ruleset as any[]) {
      if (!rule || typeof rule !== "object") continue
      if (typeof rule.permission !== "string") continue
      if (rule.permission !== permission && rule.permission !== "*") continue
      const pattern = typeof rule.pattern === "string" ? rule.pattern : "*"
      if (!globToRegExp(pattern).test(target)) continue
      if (rule.action === "allow") sawAllow = true
      else sawOther = true
    }
    if (!(sawAllow && !sawOther)) return null
  }
  return "allow"
}

export default {
  id: "coder-island",

  async server(ctx: any) {
    directory = ctx?.directory ?? ""
    diag(`server() keys=${JSON.stringify(Object.keys(ctx || {}))} directory=${directory}`)

    const beat = setInterval(() => {
      beats += 1
      const tally = Object.entries(eventCounts)
        .map(([k, v]) => `${k}=${v}`)
        .join(" ")
      diag(`beat ${beats} sessionId=${sessionId ?? "null"} events=[${tally}]`)
      void announce(true)
    }, HEARTBEAT_MS)
    // A plugin must never be the reason the agent process stays alive.
    if (typeof (beat as any)?.unref === "function") {
      ;(beat as any).unref()
    }

    return {
      // The kernel calls this for every bus event and does not await it, so a
      // slow or failed send here can never block CodeArts.
      event: async (payload: any) => {
        try {
          const envelope = payload?.event ?? payload
          const type: string | undefined = envelope?.type
          if (!type) return

          eventCounts[type] = (eventCounts[type] ?? 0) + 1

          const nextSession = resolveSessionBinding(sessionId, type, envelope?.properties)
          if (nextSession && nextSession !== sessionId) {
            diag(
              `session ${sessionId ? "rebind" : "resolved"} ` +
                `old=${sessionId ?? "null"} new=${nextSession} from=${type}`
            )
            sessionId = nextSession
            await announce(true)
          } else if (sessionId) {
            // Refresh on traffic as well as on the clock: if the timer is ever
            // throttled or dropped, ordinary events keep the row alive.
            await announce()
          }

          if (type === "session.idle" && sessionId) {
            // The kernel spawns child sessions on the same bus — measured
            // 2026-11-20: an "Auto-Memory Extraction" child (parentID=ses_silent)
            // publishes its own session.idle mid-task, and relaying that as the
            // main session's turn end flipped the row to "Just finished" while
            // the task was still running (ses_e09c: child idle 07:49:39, main
            // session kept working until its own idle at 07:51:55). Only the
            // tracked session's idle may end a turn.
            const eventSessionId = extractSessionId(envelope?.properties)
            if (eventSessionId === sessionId) {
              await send("event-ca", {
                session_id: sessionId,
                hook_event_name: "session.idle",
              })
            }
          }

          if (type === "session.status" && sessionId) {
            // The kernel's own work signal: `session.status {type:"busy"}`
            // fires on every work resumption (measured 28/session). The row
            // needs it to leave its initial state mid-task — before this
            // relay the row sat at "Ready" for the whole run, because the
            // white-card flood that used to drive it by accident is gone
            // (docs/codearts-card-volume.md). Same session filter as idle:
            // child sessions publish here too. The app maps it back to
            // `.running` without touching the subtitle (AgentManager).
            const eventSessionId = extractSessionId(envelope?.properties)
            if (eventSessionId === sessionId) {
              const statusType = extractStatusType(envelope?.properties)
              if (statusType === "busy") {
                await send("event-ca", {
                  session_id: sessionId,
                  hook_event_name: "session.status",
                  tool_input: { status: "busy" },
                })
              }
              // The idle half of the same signal is the turn end. The kernel
              // cascades a separate `session.idle` event from this exact
              // point (measured in the 26.11.11 binary), but that event
              // stopped reaching plugins — the last one the app ever saw
              // was 2026-11-05, across a binary upgrade, while busy keeps
              // arriving. Translating here restores the end signal the row
              // was stuck without: running rows never flipped back
              // (2026-11-20, ses_e086). The app already handles
              // `session.idle` ("Stop" case: .justFinished + sound +
              // marker), so this is a drop-in replacement, and the same
              // session filter keeps child sessions from ending the main
              // row (an "Auto-Memory Extraction" child publishes idle too,
              // AGENTS §7.1 item 26).
              if (shouldRelayIdle(sessionId, eventSessionId, statusType)) {
                await send("event-ca", {
                  session_id: sessionId,
                  hook_event_name: "session.idle",
                })
              }
            }
          }

          // Questions are the other thing the kernel publishes that the notch
          // never heard about. The kernel does not await this hook, so neither
          // the relay nor a held question connection can stall CodeArts — but
          // both stay bounded (AGENTS §7.1 item 20).
          const relay = questionRelay(sessionId, type, envelope?.properties)
          if (relay) {
            if (
              relay.hookEventName === "QuestionAsked" &&
              questionAskMode(relay.toolUseId, relay.questions) === "answer"
            ) {
              // One question with one id: `question-ca` draws the card and keeps
              // this connection open until the notch decides. Nothing reaches the
              // kernel unless the body carries answers — `×`, TTL, a disabled
              // notify switch and an unparseable ask all answer `{}` (AGENTS
              // §6.4), and the TUI keeps its own prompt in every one of those.
              const reply = await request(
                "question-ca",
                {
                  session_id: sessionId,
                  request_id: relay.toolUseId,
                  tool_input: { questions: relay.questions },
                  cwd: directory,
                },
                QUESTION_WAIT_MS
              )
              const answers = questionAnswersToPost(reply)
              if (!answers) {
                diag(`question.hold -> nothing id=${relay.toolUseId}`)
              } else {
                await postQuestionAnswer(ctx?.client, relay.toolUseId, answers)
              }
            } else {
              // Several questions in one ask, or no id: the card answers one
              // question at a time, so this stays the read-only notify + jump
              // batch 2 shipped. `send` is fire-and-forget, so a slow socket
              // cannot wedge a question.
              await send("event-ca", {
                session_id: sessionId,
                hook_event_name: relay.hookEventName,
                tool_use_id: relay.toolUseId,
                ...(relay.questions.length > 0
                  ? { tool_input: { questions: relay.questions } }
                  : {}),
              })
            }
          }
        } catch (e: any) {
          diag(`event threw ${e?.message ?? ""}`)
        }
      },

      // CodeArts blocks the whole tool call until this resolves (ADR 0008), so
      // every path here is bounded by PERMISSION_WAIT_MS. Anything uncertain
      // leaves the output untouched: `{status:"ask"}` is the kernel's own
      // default and means "show the TUI prompt", which is the safe fallback —
      // an unanswered card must never turn into an approval.
      "permission.ask": async (input: any, output: any) => {
        const started = Date.now()
        // TEMPORARY: the hook's input shape is only partly documented (the
        // investigation could not read `tool`). Keep one line of it until the
        // card shows a real tool name.
        diag(`permission.ask input=${JSON.stringify(input).slice(0, 400)}`)
        try {
          // Suppress the card when the kernel's own ruleset is about to allow
          // the call anyway — measured 2026-11-20, the hook fires before that
          // evaluation, so drawing a card here only blocked the tool call for
          // an answer that changed nothing. The output stays untouched, so
          // the kernel still decides; see rulesetVerdict above.
          const permission = typeof input?.permission === "string" ? input.permission : ""
          const patterns: string[] = Array.isArray(input?.patterns)
            ? input.patterns.map((p: unknown) => String(p))
            : []
          if (permission && RULESET_DECIDED_PERMISSIONS.has(permission)) {
            const verdict = rulesetVerdict(input?.ruleset, permission, patterns)
            if (verdict === "allow") {
              diag(
                `permission.ask skip verdict=allow permission=${permission} ` +
                  `patterns=${patterns.length} in ${Date.now() - started}ms`
              )
              return
            }
            // Allowlisted permission but no clean verdict: the one line below
            // is what tells us the ruleset field went missing in some kernel
            // version. Everything falls back to drawing the card.
            diag(
              `permission.ask no-skip permission=${permission} ruleset=${
                Array.isArray(input?.ruleset) ? input.ruleset.length : "missing"
              }`
            )
          }
          // One key per ask, stable across the retries inside `request`, so
          // the app can tell a retry from a second question and rebind the
          // card it already drew instead of drawing another one.
          const requestKey = `${process.pid}-${started}-${Math.random()
            .toString(36)
            .slice(2, 10)}`
          const reply = await request(
            "permission-ca",
            {
              session_id: sessionId ?? input?.sessionID ?? "",
              request_key: requestKey,
              tool: typeof input?.tool === "string" ? input.tool : (input?.tool?.name ?? ""),
              permission: input?.permission ?? "",
              patterns: Array.isArray(input?.patterns) ? input.patterns : [],
              cwd: directory,
            },
            PERMISSION_WAIT_MS
          )
          if (reply?.status === "allow") output.status = "allow"
          else if (reply?.status === "deny") output.status = "deny"
          diag(`permission.ask -> ${output?.status} in ${Date.now() - started}ms`)
        } catch (e: any) {
          diag(`permission.ask threw ${e?.message ?? ""}`)
        }
      },
    }
  },
}

/// Named exports are inert: the loader reads `mod.default` only (measured,
/// docs/codearts-investigation.md §3), so this never reaches the kernel. It
/// exists so the verdict logic can be exercised against measured fixtures
/// without standing up a kernel (bun test file, docs/codearts-card-volume.md).
export const __test = {
  RULESET_DECIDED_PERMISSIONS,
  globToRegExp,
  rulesetVerdict,
  extractStatusType,
  shouldRelayIdle,
  mayRetryRequest,
  questionRelay,
  questionAskMode,
  questionAnswersToPost,
  resolveSessionBinding,
}
