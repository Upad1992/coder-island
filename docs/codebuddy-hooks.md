# CodeBuddy CLI Hooks — Capability & Probe Results

Reference for adapting CodeBuddy CLI into Coder Island. Two kinds of statements below,
kept apart on purpose:

- **documented** — quoted from the hook docs embedded in the CodeBuddy binary
- **measured** — observed on this machine on 2026-10-20
- **unconfirmed** — neither, do not build on it

Source of truth: hook docs embedded in `/opt/homebrew/Cellar/codebuddy-code/2.167.0/bin/codebuddy`
(they correspond to `docs/hooks.md` in the CodeBuddy repo). There is no `codebuddy hooks` subcommand.

## 0. Correction — the embedded doc page is stale (2026-10-20)

The event table in §2 was taken from an **outdated** doc page inside the binary. The binary's
own type declarations and call sites prove this version supports the full Claude-style event
set, including `PermissionRequest`, which **can return an allow/deny decision**.

Evidence (all from `strings`/`grep` on the 2.167.0 binary, i.e. shipped code, not prose):

| Finding | Where |
|---|---|
| `Pl.PERMISSION_REQUEST="PermissionRequest"`, plus `PermissionDenied`, `SubagentStart`, `StopFailure`, `ConfigChange`, `InstructionsLoaded`, `TaskCreated`, `TaskCompleted`, `TeammateIdle`, `Setup`, `PreModelSwitch`, `PostModelSwitch`, `MessageDisplay`, `PostToolBatch`, `WorktreeCreate/Remove` | hook event-name enum |
| `executePermissionRequestHooks(...)` builds `{session_id, transcript_path, cwd, hook_event_name:"PermissionRequest", tool_name, tool_input, permission_suggestions?}` and returns `{decision}` | session lifecycle manager |
| `PermissionRequestDecision = { behavior:'allow'; updatedInput?; updatedPermissions? } \| { behavior:'deny'; message?; interrupt?:true }` | type declaration — **byte-for-byte the same shape as Claude Code's** |
| Result-key map: `PermissionRequest → 'decision'` | `hookSpecificOutput` key map |
| Changelog inside the binary: "Hook 事件扩展（C1 批次）：新增 8 个 hook 事件 — PermissionRequest / PermissionDenied（权限审批前后可拦截）…" | embedded release notes |
| `hasHooks(name)` reads `settingsManager.get("hooks")[name]` with no whitelist — a `PermissionRequest` key in `~/.codebuddy/settings.json` is picked up | `HookManager.getHooks` |
| `BaseHookInput = { session_id, transcript_path, cwd, prompt_id?, permission_mode?, agent_id?, agent_type?, effort? }` | type declaration |
| `AskUserQuestion` is the exact tool name; `notification_type` defaults to `"permission_prompt"` | tool-name enum / notification payload builder |

Consequence: **§2's "Notification cannot be used for in-place approval" and §6's "No in-place
approval" are superseded.** CodeBuddy can mirror the Claude path exactly — same hook event,
same decision schema, same `permission_suggestions` for "allow and don't ask again".

Still unconfirmed (needs a live interactive probe): whether the TUI path really dispatches
`PermissionRequest` for every prompt (the code path is shared with REPL/SDK, so it should),
and how a hook timeout behaves when the app is hung.

## 1. Configuration

User-level config lives in `~/.codebuddy/settings.json` under the `hooks` key. Project-level
`.codebuddy/settings.json` and `.codebuddy/settings.local.json` also exist. **Hooks from different
scopes are merged, not overridden; all matching hooks for an event run in parallel.** (documented)

Schema is identical to Claude Code's:

```json
{ "hooks": { "EventName": [ { "matcher": "ToolPattern",
    "hooks": [ { "type": "command", "command": "...", "timeout": 30 } ] } ] } }
```

- `matcher` is a case-sensitive regex over tool names, only used by `PreToolUse` / `PostToolUse`.
  `*`, `""` or omitting it matches everything. (documented)
- `timeout` is per-hook-entry, in seconds. **Default value is inconsistent in the docs** (60s in the
  guide, 30s in the prompt-hook section) — treat as unconfirmed and always set it explicitly.
- Hook feature is marked **Beta**. (documented)

## 2. Events

| Event | Fires when | matcher | Can return a decision |
|---|---|---|---|
| `PreToolUse` | before a tool runs | yes | **yes** — allow / deny / ask |
| `PermissionRequest` | **when the permission dialog would appear** | yes (tool name) | **yes** — allow / deny (see §0) |
| `PermissionDenied` | a tool call was denied | yes | `retry` |
| `PostToolUse` | after a tool succeeds | yes | no (can replace output) |
| `Notification` | permission request, or 60s of no input | partial | **no** — display only |
| `UserPromptSubmit` | user submits a prompt | no | yes (can block the prompt) |
| `Stop` | main agent finishes responding | no | yes (can keep it going) |
| `SubagentStop` | a Task subagent finishes | no | yes |
| `PreCompact` | before context compaction | yes (manual/auto) | yes (blocks compaction) |
| `PostCompact` | after compaction | no | no — observation only |
| `SessionStart` | session created or resumed | yes | no |
| `SessionEnd` | session ends | yes | no |

Consequence that matters here: **`Notification` cannot be used for in-place approval** — it carries
no decision channel. But `PermissionRequest` can, and it fires exactly when a prompt would appear
(see §0). `PreToolUse` also fires on *every* tool call whether or not a prompt would have appeared,
so it is the wrong event for approval cards — `PermissionRequest` is the right one.

## 3. Decision output (`PreToolUse`)

```jsonc
{ "hookSpecificOutput": { "hookEventName": "PreToolUse",
    "permissionDecision": "allow" | "deny" | "ask",
    "permissionDecisionReason": "...",
    "modifiedInput": { "field": "new value" } } }
```

On exit code 2, stdout text (`reason` / `stopReason`) takes priority over stderr; stderr is only a
fallback. (documented)

## 4. Payload

Common fields: `session_id`, `transcript_path`, `cwd`, `permission_mode`, `generation_id`,
`hook_event_name`.

Per-event: `PreToolUse` adds `tool_name` + `tool_input`; `PostToolUse` adds `tool_response`;
`Notification` has `message` + `notification_type` (e.g. `permission_prompt`); `UserPromptSubmit`
has `prompt`; `Stop` has `stop_hook_active`; `PreCompact` has `trigger`; `SessionEnd` has `reason`.

**No `pid`, no `tty`, no terminal identifier in the payload.** (documented + measured)

## 5. Probe: what a hook subprocess can actually see

Method — isolated, no global config touched:

```bash
codebuddy -p "Use the Bash tool to run exactly: echo probe-ok" -y --port 51987 \
  --settings '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[
    {"type":"command","command":"bash /tmp/cb-probe.sh PreToolUse","timeout":10}]}]}}'
```

Results (measured):

| Question | Result |
|---|---|
| Does `--settings` inline hooks fire? | yes, without modifying `~/.codebuddy/settings.json` |
| Is a second instance possible? | yes, but it needs an explicit `--port`; otherwise `Failed to start server (port in use)` |
| What is `$PPID` inside the hook? | **the agent process itself** — no intermediate shell (`pid=38239(bash) ppid=37734(codebuddy)`) |
| Can the hook resolve a tty? | yes — `ps -o tty= -p $PPID` returned a real pty |
| Is terminal identity inherited? | **yes** — `ITERM_SESSION_ID`, `TERM_SESSION_ID`, `TERM_PROGRAM=iTerm.app` all present in the hook env |
| Extra payload fields beyond the docs | `call_id`, `tool_use_id`, `agent_type`, `client`, `version`, `model` |

Caveat: the probe ran inside a tool-spawned pty, so the tty it resolved belongs to that pty, not to an
interactive iTerm tab. The *mechanism* is proven; the tab-level result must be confirmed once with a
real interactive session.

## 6. What this means for Coder Island

- **Permission card**: trigger from `PermissionRequest`, return the Claude-style
  `hookSpecificOutput.decision` object verbatim — the schema is identical, so
  `HookServer.buildPermissionHookOutput` needs no changes.
- **Jump back**: prefer `ITERM_SESSION_ID` (tab identity, immune to tty reuse), fall back to the
  `$PPID` tty. The hook must pass whichever it resolves into the local socket payload.
- **In-place approval is possible** (§0). `PreToolUse` remains a bad approval trigger because it
  fires for calls that would never prompt; `PermissionRequest` does not have that problem.

## 7. Unconfirmed

- Default `timeout` value (docs contradict each other).
- Exact `notification_type` values for a real permission prompt in an interactive session.
- Whether iTerm2's AppleScript `unique id of session` uses the same separator as `ITERM_SESSION_ID`
  (`w0t2p0:GUID` vs `w0t2p0-GUID`) — verify before relying on session-id matching.

## 8. Measured on a real TUI session (2026-10-20, after install)

Hooks installed into `~/.codebuddy/settings.json` (`PermissionRequest` with an empty matcher,
plus `PostToolUse` / `Stop` / `UserPromptSubmit`, no `PreToolUse`). Observations:

| Observation | How it was seen |
|---|---|
| `PostToolUse` fires in a normal interactive session and reaches the app | `status-trace.log`: `[hook_event] agent=codebuddy ... reason=hook=PostToolUse` |
| `session_id` in the payload matches the `sessionId` in `sessions/<pid>.json` | same trace line resolves to the scanned session, id-for-id |
| Session discovery works with several CodeBuddy processes open at once | 3 concurrent sessions, one `<pid>.json` each, all listed with their own cwd |
| `ITERM_SESSION_ID` format is `w0t2p0:GUID` (colon separator) | probe hook env dump |
| `PermissionRequest` does **not** fire headless | `codebuddy -p` without `-y` replies "非交互模式下没有权限弹窗可用" and no hook runs |

`PermissionRequest` **does** fire in a real interactive permission prompt (measured 2026-10-20
23:06, `hook-payloads.log`), carrying the same `tool_name` / `tool_input` /
`permission_suggestions` shape as Claude Code — with a different suggestion structure, see §9.

## 9. What the interactive TUI actually honours (CodeBuddy 2.167.0)

Measured on 2.167.0 — **re-test after every CodeBuddy upgrade**, this is version-specific.

| Decision field | Honoured? | Evidence |
|---|---|---|
| `decision.behavior` = `allow` | ✅ | the tool runs |
| `decision.behavior` = `deny` | ✅ | the call fails and the agent quotes `decision.message` back |
| `decision.message` on deny | ✅ | agent echoed it verbatim as `Error: …` |
| `decision.updatedPermissions` | ❌ **ignored** | three identical `PermissionRequest`s prompted three times even after "Yes, and don't ask again"; `[Approve] Added to always-approve cache` never appears in `~/.codebuddy/logs/<date>/<project>.log`, although it does when the same option is picked in CodeBuddy's own dialog |
| `decision.updatedInput` | ❓ untested |

Why: on the interactive path the permission check returns as soon as `behavior === "allow"`
(`if (Ng?.behavior === "allow") return …`), before anything reads `updatedPermissions`. The
`toolAlwaysApprovalService.approve()` call that would record the rule lives on the host/IDE
channel, which this path never reaches.

Consequence for the card: **hide "Yes, and don't ask again" for CodeBuddy.** A button that
silently does nothing is worse than no button — the user walks away believing the rule stuck.
Claude Code keeps the button; there it is verified working.

Consequence for denial reasons: `message` is delivered, but only as the *tool error*, so it
carries error weight rather than instruction weight. The deny text is therefore phrased as an
imperative ("Do not retry it as-is. Instead, do this: …") to give the model a chance of acting
on it.

## 10. Jump back needs no CodeBuddy-specific code (measured 2026-10-20)

The existing tty path already lands on the right tab, because the session's pid comes straight
from `~/.codebuddy/sessions/<pid>.json`:

| Step | Evidence |
|---|---|
| the session file carries the real agent pid | file read |
| `ps -o tty -p <pid>` returns a real pty (`ttys006` …) | measured on three live sessions |
| ancestor walk `codebuddy → zsh → login → iTermServer-3.7.5` hits the `iterm` alias → `iTerm2` | `AgentManager.detectTerminalForProcess` |
| the app's AppleScript tty match returns `matched` | measured with the same script the app runs |

So `ITERM_SESSION_ID` is **not wired up**, deliberately. Facts recorded for whoever needs it:

- `ITERM_SESSION_ID` is `w0t2p0:GUID`.
- iTerm's AppleScript `id of session` is the **bare GUID** — neither `w0t2p0:GUID` nor
  `w0t2p0-GUID`. Split on `:` and compare the tail.
- Its only advantage over tty is surviving tty reuse, which requires a dead agent pid — and a
  dead pid means the session is no longer listed. Upgrade path, not a known bug.
