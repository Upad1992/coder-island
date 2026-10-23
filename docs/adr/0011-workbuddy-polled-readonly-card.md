# WorkBuddy: poll its own database, show a read-only card

`SRS.md` phase 8 assumed WorkBuddy could be wired like the other CLI agents. It
cannot: WorkBuddy is a GUI over the CodeBuddy CLI, and the tool that asks the
user a question dispatches no hook at all. Everything below is measured; the
raw experiment log is `docs/workbuddy-dumate-investigation.md` §4.

## What the probes proved

- `PreToolUse` + `matcher: AskUserQuestion` — silent, while the same session's
  transcript proves the tool ran.
- `PermissionRequest` — silent for the same call.
- Control: a `PreToolUse` + `matcher: Bash` hook (rtk) does fire in the same
  serve-mode session, so hooks as a mechanism are alive. The difference is the
  tool: WorkBuddy routes the question through its own `requestPermission`
  channel before the tool executes.
- The first attempt used `hooks.AskUserQuestion`, which is not an event name at
  all and was silently ignored. That run measured nothing and is not evidence.

What *is* reachable, with no configuration change and no injection:

| Signal | Where |
|---|---|
| `working` / `pending` / `completed` | `~/.workbuddy/workbuddy.db`, `sessions.status` |
| the question text and its options | `~/.workbuddy/projects/<slug>/<sessionId>.jsonl`, the last `function_call` named `AskUserQuestion` that has no matching `function_call_result` |

## Decision

Poll the database and render a **read-only** card. No approve, no deny, no
options list. `pending` maps to `.waiting` and carries the question text;
`working` maps to `.running`; a `completed` row that appeared after launch maps
to `.justFinished`. Capability ceiling is `[.notify, .jump]`, same as Trae.

Reading is throttled: `stat` the database and its WAL first, only shell out to
`/usr/bin/sqlite3 -json` when mtime or size changed. No `libsqlite3` link, no
project-file change; the repo already spawns `Process` for other probes.

The card shows the question and one hint line, `Answer in WorkBuddy — this agent
cannot take answers from Coder Island`, and the entire card is the jump action.
That form exists because of the 6.5 record in `SRS.md`: a read-only card that
renders option rows looks answerable and the user concludes "clicking does
nothing". No options are drawn, so nothing can be mistaken for a button.

`pending` covers both "waiting for a permission decision" and "waiting for an
answer", and the database does not distinguish them. The copy therefore says
"waiting for you" and never "waiting for approval".

## Identity: borrowed sprite, own tint

WorkBuddy's icon is CodeBuddy's pixel character tinted teal
(`0.10, 0.72, 0.65`). The backend *is* the CodeBuddy CLI, so sharing the sprite
is honest, and the tint is what keeps two rows from reading as the same agent.
This is a placeholder, not a design: the user will unify the icon set later.

**When that happens, these six places are the whole job:**

| File | Line (as of this ADR) | What |
|---|---|---|
| `Views/AgentRowView.swift` | 108 | session-row sprite |
| `Views/AgentRowView.swift` | 317 | idle/brand colour |
| `Views/NotchView.swift` | 625 | usage button sprite |
| `Views/NotchView.swift` | 1354 | tab-strip sprite |
| `Views/NotchView.swift` | 1495 | compact-bar sprite |
| `Views/SettingsView.swift` | 1120, 1186 | settings previews |

Every one of them is marked `TODO(workbuddy)` in the source, so
`rg "TODO\(workbuddy\)"` finds them after the line numbers drift. The colour is
a literal at each site, matching how Trae and CodeArts were added; there is no
shared palette constant to update, and introducing one is out of scope here.

## Consequences

- The whole integration depends on WorkBuddy's private schema. An upgrade can
  break it silently, so a failed query writes a trace line
  (`workbuddy-scan`) instead of just returning nothing — otherwise the symptom
  is "WorkBuddy stopped notifying" with no lead.
- Rows can be left in `working` forever after a crash (one dates from
  2026-09-26), so `working`/`pending` are only honoured inside a 30-minute
  activity window, and a finished card lives 10 minutes, same as Trae.
- In `bypassPermissions` — which is what this machine runs — `pending` comes
  from questions only. If the user switches modes, real permission prompts will
  also surface as `pending`; the card stays correct but cannot clear them.
- Revisit if: WorkBuddy starts dispatching a hook for `AskUserQuestion`, its
  database schema changes, or it exposes a public notification/IPC surface.
