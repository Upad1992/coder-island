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
// script does. Every await below is bounded by SOCKET_TIMEOUT_MS.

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

// Wire format is "<ACTION>[ <pid>]\n<JSON payload>" followed by a half-close:
// the server only dispatches a connection once it has seen EOF.
function send(action: string, payload: Record<string, unknown>): Promise<boolean> {
  return new Promise((resolve) => {
    let settled = false
    const finish = (ok: boolean, detail = "") => {
      if (settled) return
      settled = true
      diag(`send ${action} -> ${ok ? "ok" : "fail"} ${detail}`)
      resolve(ok)
    }
    try {
      const socket = connect(SOCKET_PATH)
      socket.setTimeout(SOCKET_TIMEOUT_MS)
      socket.on("connect", () => {
        const line = `${action} ${process.pid}`
        socket.write(line + "\n" + JSON.stringify(payload), () => socket.end())
      })
      socket.on("timeout", () => {
        socket.destroy()
        finish(false, "timeout")
      })
      socket.on("error", (e: any) => finish(false, `${e?.code ?? ""} ${e?.message ?? ""}`))
      socket.on("close", () => finish(true))
    } catch (e: any) {
      finish(false, `throw ${e?.message ?? ""}`)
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
    }
  },
}
