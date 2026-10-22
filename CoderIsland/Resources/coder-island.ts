// Coder Island plugin for CodeArts.
//
// Installed at ~/.codeartsdoer/plugins/coder-island.ts. CodeArts is a fork of
// opencode and loads external plugins from that directory at startup.
//
// The plugin does two things: announce the session so Coder Island can show a
// row for it, and relay "this turn ended".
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

/// A round trip that must carry an answer back. Unlike `send`, this one cannot
/// half-close: the server would have nobody left to reply to (measured — a
/// Node client reads our reply 0–2 times in 10 after `end()`, while a Python
/// client gets 10 of 10). So the connection stays open and the server answers
/// as soon as the body is complete (`HookServerSocket` dispatches early for
/// this one action only).
function request(
  action: string,
  payload: Record<string, unknown>,
  timeoutMs: number
): Promise<any | null> {
  return new Promise((resolve) => {
    let settled = false
    let buffer = ""
    let socket: ReturnType<typeof connect> | null = null

    const done = (value: any | null) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      try {
        socket?.destroy()
      } catch {
        // Already gone.
      }
      resolve(value)
    }

    const timer = setTimeout(() => {
      diag(`request ${action} -> timeout after ${timeoutMs}ms`)
      done(null)
    }, timeoutMs)

    try {
      socket = connect({ path: SOCKET_PATH, allowHalfOpen: true })
      socket.on("connect", () => {
        socket!.write(`${action} ${process.pid}\n` + JSON.stringify(payload))
      })
      socket.on("data", (chunk) => {
        buffer += chunk.toString()
        try {
          done(JSON.parse(buffer))
        } catch {
          // Body not complete yet — keep reading.
        }
      })
      socket.on("error", (e: any) => {
        diag(`request ${action} -> fail ${e?.code ?? ""}`)
        done(null)
      })
      socket.on("close", () => done(null))
    } catch (e: any) {
      diag(`request ${action} -> throw ${e?.message ?? ""}`)
      done(null)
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

export default {
  id: "coder-island",

  async server(ctx: any) {
    directory = ctx?.directory ?? ""
    diag(`server() keys=${JSON.stringify(Object.keys(ctx || {}))} directory=${directory}`)

    const beat = setInterval(() => {
      beats += 1
      diag(`beat ${beats} sessionId=${sessionId ?? "null"}`)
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

          if (!sessionId) {
            sessionId = extractSessionId(envelope?.properties)
            if (sessionId) {
              diag(`session resolved id=${sessionId} from=${type}`)
              await announce(true)
            }
          } else {
            // Refresh on traffic as well as on the clock: if the timer is ever
            // throttled or dropped, ordinary events keep the row alive.
            await announce()
          }

          if (type === "session.idle" && sessionId) {
            await send("event-ca", {
              session_id: sessionId,
              hook_event_name: "session.idle",
            })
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
        try {
          const reply = await request(
            "permission-ca",
            {
              session_id: sessionId ?? input?.sessionID ?? "",
              tool: input?.tool ?? "",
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
