# CodeBuddy CLI Hooks — Capability & Probe Results

Reference for adapting CodeBuddy CLI into Coder Island. Two kinds of statements below,
kept apart on purpose:

- **documented** — quoted from the hook docs embedded in the CodeBuddy binary
- **measured** — observed on this machine on 2026-10-20
- **unconfirmed** — neither, do not build on it

Source of truth: hook docs embedded in `/opt/homebrew/Cellar/codebuddy-code/2.167.0/bin/codebuddy`
(they correspond to `docs/hooks.md` in the CodeBuddy repo). There is no `codebuddy hooks` subcommand.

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
| `PostToolUse` | after a tool succeeds | yes | no (can replace output) |
| `Notification` | permission request, or 60s of no input | partial | **no** — display only |
| `UserPromptSubmit` | user submits a prompt | no | yes (can block the prompt) |
| `Stop` | main agent finishes responding | no | yes (can keep it going) |
| `SubagentStop` | a Task subagent finishes | no | yes |
| `PreCompact` | before context compaction | yes (manual/auto) | yes (blocks compaction) |
| `PostCompact` | after compaction | no | no — observation only |
| `SessionStart` | session created or resumed | yes | no |
| `SessionEnd` | session ends | yes | no |

Consequence that matters here: **`Notification` cannot be used for in-place approval.** It carries no
decision channel. The only event that can approve/deny a tool call is `PreToolUse`, which runs on
*every* tool call whether or not a prompt would have appeared.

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

- **Notification card**: trigger from `Notification`. Card is notification-only for this platform —
  no allow/deny buttons, only "jump back".
- **Jump back**: prefer `ITERM_SESSION_ID` (tab identity, immune to tty reuse), fall back to the
  `$PPID` tty. The hook must pass whichever it resolves into the local socket payload.
- **No in-place approval**: rejected because `PreToolUse` runs on every tool call and there is no
  event that fires only when a prompt is about to appear.

## 7. Unconfirmed

- Default `timeout` value (docs contradict each other).
- Exact `notification_type` values for a real permission prompt in an interactive session.
- Whether iTerm2's AppleScript `unique id of session` uses the same separator as `ITERM_SESSION_ID`
  (`w0t2p0:GUID` vs `w0t2p0-GUID`) — verify before relying on session-id matching.
