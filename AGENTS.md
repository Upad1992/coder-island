# AGENTS.md

> Project background for agent sessions. For the full execution plan, read SRS.md §13.

## 1. Project Overview

This is a fork of [Coder Island](https://github.com/luokebi/coder-island) — a macOS notch notification tool for coding agents (Claude Code, Codex CLI). The goal is to extend it into a **multi-agent notification hub** that supports:

- **Claude Code** (already supported by upstream)
- **CodeBuddy CLI** (new)
- **Trae CN** (new, GUI-based)
- **CodeArts CLI** (future / backlog)

## 2. Why This Fork

The user runs multiple agents in parallel. Bark (phone push) is unreliable — notifications get buried and forgotten, and answering requires switching back to the agent's window manually. Coder Island solves this with a full-screen-visible notch panel that shows permission prompts and supports direct approval + jump-back to the agent's terminal tab.

## 3. Core Requirements

1. **Full-screen-visible notification** — must work across all Spaces and full-screen apps
2. **Permission approval in-place** — Allow / Deny / multi-select / text input directly on the notch card
3. **Reliable jump-back** — click to jump to the exact agent window/tab (iTerm2 tabs already verified working)
4. **Multi-agent queue** — multiple pending requests shown as tabs (like iTerm2 tabs)
5. **Per-platform feature switches** — e.g. if Trae in-place approval is buggy, disable it and keep only notification + jump

## 4. Environment

- macOS 15.7.9 (Sequoia)
- Xcode 16.4
- Swift language mode: 5.0 (DO NOT upgrade)
- No XcodeGen dependency (project files are hand-maintained)

## 5. Branch Strategy

| Branch | Purpose |
|--------|---------|
| `main` | upstream original, do not touch |
| `stable` | my stable branch — only verified, accepted code goes here |
| `feat/multi-agent-notch` | active development branch — all work happens here |

Rules:
- Develop on `feat/multi-agent-notch`
- Each phase verified + accepted → merge into `stable` + tag (e.g. `v0.1-base`, `v0.2-codebuddy`)
- Roll back to last tag if something breaks

## 6. Red Lines (Never Break)

1. **Do not upgrade Swift language mode** (stays 5.0)
2. **Do not touch the window layer** (`NotchWindow.swift`)
3. **No third-party dependencies** (no SPM, no CocoaPods)
4. **Never auto-approve permissions**
5. **Do not introduce XCTest** — use the existing custom test pattern (`ParserTestCase`)
6. **Do not make the project depend on XcodeGen**
7. **Strict phase order** — complete and verify one phase before starting the next
8. **Every change must compile** before continuing

## 7. Testing Strategy

Do NOT write full test coverage. Only add targeted tests for high-risk modules:

- `settings.json` write protection (backup / validate / rollback)
- tty matching for tab jump (match / reuse / degrade)
- Timeout mechanism (timeout fallback / no false trigger)
- New platform state parsing (regression tests)

Do NOT test: UI views, AppleScript jump, window layer.

## 7.1 Known Environment Traps (durable — do not re-learn these)

1. **Running `--run-parser-tests` while the app is running kills the hook socket.**
   The test run boots a *second* app instance; it rebinds `~/.coder-island/hook.sock`, and
   when that instance exits the path is left pointing at a dead listener. The original app
   keeps an fd but every hook then fails with `Connection refused` — silently, because the
   hook scripts `exit 0` on failure.
   *Symptom*: `~/Library/Logs/CoderIsland/hook-ingress.log` stops mid-stream, and even
   `PostToolUse` events stop arriving.
   *Recovery*: `pkill -x "Coder Island"; rm -f ~/.coder-island/hook.sock; open -a "/Applications/Coder Island.app"`.
   *Always check the ingress log tail before concluding "the hook didn't fire".*

2. **`xcodebuild … | tail` returns `tail`'s exit code**, so a failed build looks successful.
   Redirect to a file and check for `** BUILD SUCCEEDED **`.

3. **`debugLog()` goes to `os_log`, not a file** — `log show` often misses it. Write to a
   file explicitly if you need it persisted.

## 7.2 Researching platform behaviour (docs lag; the binary doesn't)

For every agent CLI except Claude Code, **treat its docs as possibly stale** and verify against the
shipped artifact before designing around a claim. This project already paid for that lesson: the
hook docs embedded in CodeBuddy 2.167.0 say `PermissionRequest` doesn't exist / can't decide, while
the same binary's type declarations and call sites show it does (see `docs/codebuddy-hooks.md` §0).

Readable artifacts on this machine:

| Agent | Artifact | How to read |
|---|---|---|
| CodeBuddy | `/opt/homebrew/Cellar/codebuddy-code/<ver>/bin/codebuddy` | `strings` / byte-grep; minified JS inside a Mach-O |
| Claude Code | `/opt/homebrew/Caskroom/claude-code/<ver>/claude` | same; useful as the reference implementation to diff against |
| Trae CN | `/Applications/Trae CN.app/Contents/Resources/app` | unpacked Electron app, plain JS |
| Codex | `codex-rs` sources / `~/.codex` | see `docs/` and the app-server protocol types |

Method: grep for **type declarations** (`type X = {…}`) and **call sites**, not prose. A type
declaration plus a call site is stronger evidence than a doc page; a doc page alone is the weakest.
State the evidence class in what you write (documented / measured / inferred).

What you *cannot* read is the runtime state of an interactive session. When a question needs a
human to trigger something (a permission dialog, a GUI click), say exactly what to run and what to
look for instead of guessing — and check the ingress log before concluding "it didn't fire".

## 8. Key Files

| File | Purpose |
|------|---------|
| `SRS.md` | Full requirements + execution plan (§13 = task list). **Read this first.** |
| `HANDOFF.md` | Current position, build/verify loop, environment traps, next step. Read when resuming work. |
| `CONTEXT.md` | Domain glossary — the canonical name for each concept (TTL vs hook timeout, jump back vs degrade). |
| `docs/adr/` | Decisions that deviate from the obvious path, with reasons. |
| `CoderIsland/` | App source code (`Agents/`, `HookServer/`, `Views/`, `Window/`, `Usage/`, `Audio/`) |
| `CoderIsland.xcodeproj/` | The actual Xcode project (edit here). No `project.yml` exists. |
| `BUILD.md` | Build instructions (self-signed cert, build, run) |

## 9. Communication Rules

- Announce what you're about to do before each task
- After each task: list files changed + how to verify
- Ask when unsure — don't guess
- One task at a time — wait for confirmation before continuing

## 10. Commit Convention

Format: `<type>(<scope>): <subject in Chinese>`, followed by bullet-only body lines starting with `- `.

- Subject stays 50-72 characters, imperative, no trailing period.
- Write the message to a temp file and use `git commit -F <file>`; verify with `git log -1` (the exit code is not trustworthy here).
- Split commits by nature (code fix vs docs) — never mix them in one commit.
- **Committing on your own is allowed** once a logical unit is complete.
- **Never `git push`, never tag, never merge** — those belong to the user.

