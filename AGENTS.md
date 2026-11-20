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
   - Counts as a dependency: an SPM package, a Pod, vendored library source,
     or a non-system `.framework` / `.tbd` to link. The shipped bundle must
     contain only Apple SDK frameworks plus this repo's source.
   - Does NOT count: Apple SDK modules (SwiftUI / AppKit / Foundation), system
     binaries shipped with macOS (`/usr/bin/sqlite3`, `osascript`, `ps`), and
     development-time tools.
   - Prefer, in order: a system API → a design that avoids the need → ask the
     user. A real library is the user's decision, never a silent deviation.
     Hand-writing a wheel is the accepted cost of this rule, not a reason to
     break it.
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

4. **Synthetic clicks do not work.** `AXIsProcessTrusted()` is always false inside a
   `swift -e` child, because TCC attributes the grant to the throwaway binary whose path
   changes every run; `osascript` is rejected as its own client (`-25211`).
   *Consequence*: interactive acceptance is always the user's job. Moving the pointer
   (`CGWarpMouseCursorPosition`) is fine and is how screenshots get framed.

5. **ardot MCP cannot draw prototype links**: writing `reactions` returns `updated: {}`
   and silently drops them.

6. **`.frame(maxWidth:)` on `Text` inside a horizontal `ScrollView` takes the full width.**
   Hug the content and truncate the string instead.

7. **Low-alpha white over black is eaten by the compositor.** Any small fill must be an
   explicit RGB (see `TagBadge`, `PendingTabStrip.selectedFill`).

8. **One synthetic request per process.** Two connections from the same process make the
   second `sendall` raise `BrokenPipeError`.

9. **A workflow's `parallel` / `pipeline` accepts at most 50 items**; beyond that the
   whole round produces nothing.

10. **Accessibility permission is only needed for Warp / Ghostty jumps.** iTerm2 and
    Terminal go through AppleScript. Install with `ditto` in place — deleting the bundle
    makes TCC treat it as a new app.

11. **Before claiming a hook does not fire, confirm it is actually installed** (paid for on
    2026-10-21). A `PreToolUse` + `AskUserQuestion` entry was asserted to "never fire" while
    it had simply not been written yet; it does fire, with full `tool_input` and `tool_use_id`.

12. **Never infer a session id from "the newest transcript in the directory"** (removed once,
    do not bring it back). A dead process's file is always the newest, so a live session
    inherits someone else's conversation and shows a question that never resolves.

13. **`Retire` only records endings without an answer.** A click writes `Answer`
    (added 2026-10-22). To prove a card was *not* retired you still need the log **plus**
    a screenshot.

14. **The same `×` means different things on a permission card and a question card**, and
    behaves differently on Claude vs CodeBuddy — read `docs/card-actions.md` before touching
    that code.

15. **Projects in `trustedDirectories` never raise a permission card** (measured 2026-10-22):
    with this repo listed, a batch of `git log` + `git status` executed outright and the log
    contained only `PostToolUse`. Building a pending request needs a *different* directory.
    Note the trust dialog itself does **not** silence prompts (`/private/tmp/ci-probe` still
    prompted after being trusted), so why this repo stays silent is still unexplained.

16. **Tool calls in one batch are serial** (measured 2026-10-22): with `touch` blocked on a
    card for 99 s, its sibling `git status` produced no event at all; both completed only
    after the card was answered. **Two `PostToolUse` lines in the same second are not proof
    of parallelism** — the log has one-second resolution.

17. **Nested / headless `codebuddy`** (measured 2026-10-22):
    - `-p` mode never asks for permission — it denies outright, and no `PermissionRequest`
      appears in the log ("non-interactive mode cannot prompt").
    - A nested interactive instance needs an explicit `--port`, otherwise it collides with
      the parent's fixed port (`Failed to start server. Is port … in use?`).

18. **Never kill a process you have not proven is yours** (paid for on 2026-10-22 by killing a
    live user session). pid 3863 was assumed to be a leftover from a `-p` experiment; it was
    the user's active session in `~/Workspace/Github/TyporaLinux` (`01a16102-…`), whose
    transcript stops at the moment it was killed. Two signals were already on screen and
    ignored: its start time (08:26:29) preceded the experiment (08:28:45), and its parent was
    the user's long-lived interactive zsh, not a transient shell spawned by a tool call.
    *Rule*: `ps -o pid,ppid,lstart` before any `kill` / `pkill`; when the check does not
    match, **ask** instead of letting a plausible story decide.

19. **A real `ask` is always preceded by `PreToolUse` for the same session** (measured
    2026-10-22 over 22 historical `AskUserQuestion` ingress lines: 19 had a matching
    `PreToolUse` within the previous five lines, and the 3 that did not were synthetic
    requests — `fake-ms`, `ask-peer`, and one sent with a real session id). So a bare
    `AskUserQuestion` line with no lead-in is a **synthetic request**, not a platform
    mystery. Use this before concluding that one CLI's question "leaked" into another's
    pipeline.

20. **In a CodeArts plugin, never `await` anything at plugin-load time** (paid for on 2026-10-22
    by making CodeArts unable to start). A plugin's `server(ctx)` body that awaits the ctx
    client's API **hangs forever in TUI mode** — it does not reject, does not time out, does not
    return 404. Because plugin loading is on the kernel's startup path, the TUI never renders.
    Measured four times: `eval` was logged, then nothing, and startup stalled at the same point.
    *Rule*: any `await` inside a plugin must be wrapped in `Promise.race` with an explicit
    `setTimeout`, both at load time and inside every hook (`permission.ask` is awaited serially,
    so a hung handler wedges the whole tool call). Prefer logging a known endpoint's response
    over awaiting an unknown one.
21. **The notch panel is invisible to AX reads and to synthetic input** (measured 2026-10-22
    by dispatching a computer-use agent at it, task `20261022-tab-strip-scroll-r2`):
    - its window node reports **0 AX children**, so `scroll` (which needs an `element_id`)
      has no target, and the expanded panel does **not** appear in the window enumeration
    - expansion needs a **real pointer parked on the notch**; synthetic hover did not
      trigger it, and the panel collapsed between the caller's warp and the agent's shot
    *Consequence*: tab-strip and card-interaction checks cannot be delegated to a
    computer-use agent or scripted; they are human or nothing. The overflow-scroll
    behaviour itself was verified by hand on the same day: 9 pending requests show 4
    truncated tabs with a hard right edge, and a two-finger horizontal swipe scrolls them
    normally.

22. **An observation made after a fix cannot refute the hypothesis that fix addressed**
    (paid for on 2026-10-22, twice in one day). Once the one-shot SIGPIPE handler was
    installed, a run showed 17 `EPIPE` replies with the process still alive, and that was
    read as "the reply path is exonerated". It was not: the handler had already fired at
    the top of that very run (`SIGPIPE caught` is in the same file, a few dozen lines up)
    and switched the disposition to `SIG_IGN`, so every later `EPIPE` was **post-fix
    data**. In a log, "the fix is working" and "the hypothesis was wrong" look identical.
    *Rule*: before drawing a negative conclusion from a log, search that same log for the
    trace the change under test leaves behind. If it is there, the observation is
    confounded, not contradictory. Same failure shape as reading `ENOENT` as `unlink`
    without checking whether the file still existed.
23. **A `--run-parser-tests` instance can become the resident listener** (measured 2026-10-22):
    the only running app was pid 86137, launched as `Coder Island --run-parser-tests` at
    open time, still alive 30 minutes later, owning `hook.sock` and serving cards normally.
    So the flag does not necessarily produce the "boots, tests, exits, leaves a dead socket"
    shape in item 1 — check `ps -o command` before assuming the resident instance is a
    normal launch.
24. **A subagent given an open-ended search burns its context instead of finishing**
    (measured 2026-10-23, and the same shape on 2026-10-23 WorkBuddy research). Five probe
    subagents were asked to "find any field that means waiting" across DuMate's artifacts.
    Each began at ~28k input tokens and reached 131k–182k within 12 minutes over 95–160 tool
    calls; 156 of 160 commands were distinct, so it was keyword-by-keyword `strings | rg`
    against a 100+ MB Mach-O, not a loop. Median tool latency was 0.1 s — the wall clock went
    into re-reading the swollen context, not into bash. One earlier agent did 224 calls over
    158 minutes and peaked at 329k tokens; the WorkBuddy-era probes ran 4.8–21 min at 68–161
    calls each. None of them returned a usable summary before being stopped.
    *Rule*: (a) drain the big artifact to text once (`strings bin > /tmp/x.txt`) and grep the
    text, never re-`strings` a binary per keyword; (b) put a hard budget in the prompt ("at
    most 20 tool calls, then report what you have") — none is applied by default; (c) keep
    open-ended search in the main session and delegate only work with a stop condition;
    (d) a subagent inherits none of the main session's context, so every directory it must
    rediscover is paid for once per agent. Analysis: `docs/subagent-runaway-analysis.md`.

25. **CodeArts 的 `permission.ask` 钩子在内核求值之前触发**（实测 2026-11-20，diag 卡片时间与内核
    `evaluated → action=allow` 同毫秒配对）。内核 ruleset 里厂商模板早就放行
    read/glob/grep/webfetch/external_directory(+_read)，所以这些卡是白发卡：答不答都不改变结果，
    TUI 连弹窗都没有。两个连带事实：run mode（manual/auto/full-access）只是 bash_mode 开关，只注入
    `bash:*` 规则，管不到文件权限；`edit` 的 ruleset 判定也是 allow，但真闸门是独立的 apply-patch
    对话框——按 ruleset 过滤必须配 permission 白名单，否则误杀就地审批。
    修复与验证见 `docs/codearts-card-volume.md`、`docs/adr/0014`。

26. **CodeArts 子会话与主会话共享同一条总线**（实测 2026-11-20）：内核会在任务中途派生
    「Auto-Memory Extraction」子会话（`parentID=ses_silent`，全 deny 权限）写记忆，子会话结束
    也会向总线发布自己的 `session.idle`。插件转发 idle **必须按 `sessionID` 过滤**，否则子会话
    一结束，主会话的行就被翻成 Just finished——ses_e09c 实测：子 idle 07:49:39，主会话实际
    跑到 07:51:55 才真正结束。同理，插件启动时锁定 sessionId 只认第一个 `session.created`，
    不能被子会话抢占。
    另一面：行状态的**运行中**信号要用内核的 `session.status`（属性 `{status:{type:"busy"}}`，
    实测 28 次/会话）驱动，且同样要按 sessionID 过滤——白发卡修掉后，旧的「每步弹卡」不再
    顺手把行翻成 running，没有 busy 转发行就整场停在 Ready（实测 2026-11-20）。

27. **本工作目录常有并行会话切换分支**（实测 2026-11-20）：本会话建好 `fix/codearts-card-volume`
    8 分钟后，另一个会话把它切回 stable（reflog 可见还去过 feat/zcode-notification、
    feat/qoder-cn-notification），此后本轮 9 个提交全部直接落在 stable 上，工作分支空壳停在
    创建点，直到打 tag 时才发现。*Rule*：每次 `git commit` 前先 `git branch --show-current`
    确认落点；并行任务请用 `git worktree` 各占一个目录，不要共用一个工作目录切来切去。
    发现分支与预期不符时**不要回卷引用**——其他会话可能正踩在上面，先把事实报给用户。

28. **CodeArts 26.11.11 不再向插件投递 `session.idle`**（实测 2026-11-20）：ingress 里该事件
    最后一条是 2026-11-05，跨过一次二进制升级（26.9.26→26.11.11，11-17 安装）；期间运行的
    10-22 版插件无过滤也无一条转发，证明是**收不到**而非被过滤。`session.status` 通道完好
    （busy 大量到达），且内核发布点是从 Status{idle} **级联** publish Idle（二进制实测），
    所以修复 = 插件把主会话 `session.status {type:"idle"}` 翻译成 `session.idle` 转发
    （`shouldRelayIdle`，fixtures 锁死；见 `docs/codearts-row-lifecycle.md`）。
    连带修正：item 26 前半段「子会话 idle 被转发导致行提前翻转」**不成立**——ses_e09c 时段
    diag/ingress 均无任何 idle 转发记录，当时翻转另有其因（status-trace 已轮转，无法复核）；
    item 26 的 sessionID 过滤要求本身仍有效（busy/idle 翻译路径都按它过滤）。
    诊断盲区教训：插件的 event 钩子当时**不记录收到的事件类型**，排查只能靠 send 行间接
    推断——普查计数（heartbeat `events=[type=N…]`）就是为堵这个盲区加的。

29. **hook.sock 的 accepted fd 会继承 listen fd 的 `O_NONBLOCK`，`EAGAIN` 不是 EOF**（实测 2026-11-20）：
    `HookServerSocket.start()` 为了能循环 drain accept 给 listen fd 设非阻塞，macOS 把这个状态标志传给
    每个 accepted fd；读循环 `if n > 0 {…} else { break }` 于是把"数据还没到"（`recv` 返回 -1/EAGAIN）
    读成"客户端写完关闭了"，带着未送达的 payload 关掉连接 → 客户端收到 ECONNRESET/EPIPE。A/B 各 200 次
    「connect→0–80ms 随机间隔→写」：修复前 `1 acked / 198 EPIPE / conn-drop 201`，修复后 `200 acked /
    conn-drop 0`。只有 CodeArts 插件中招，因为 Bun 在 `connect` 回调里晚一拍才写；bash helper 在 app
    被调度前已写完，所以这个竞态藏了多年。
    *Rule*：任何在此读循环新增的动作都必须走 `readAction(n:err:expired:)` 判定（ParserTests 锁死）；
    不要为了"看起来更快"把 accepted fd 改回非阻塞。另外：静默 close 的分支必须留 `conn-drop` trace——
    这条 trace 就是本轮定位手段（同 item 28 的盲区教训）。修复与备选见 `docs/adr/0017`、
    `docs/codearts-card-delivery.md`；重跑 `uv run scripts/hook-transport-bench.py 200`。

30. **CodeArts 的 `/new` 在同一进程里创建"顶层新会话"，与子会话靠 `parentID` 区分**（实测 2026-11-20）：
    插件原本锁死在第一个 `session.created`（item 26 的规矩），于是 `/new` 之后所有按 `sessionID` 过滤的
    转发——问题、busy、idle——全部被自己挡掉，Island 直接哑巴（heartbeat 计数 `session.created=2` 而
    sessionId 不变，就是现场证据）。区分依据来自二进制：后台子会话固定由
    `.create({parentID:"ses_silent", title:"Auto-Memory Extraction"})`（以及 Auto-Dream Consolidation）
    创建，**必带 parentID**；`/new` 的新顶层会话不带。
    *Rule*：跟随"无 parent 的 `session.created`"，绝不跟随带 parent 的（item 26 的保护不能丢）；
    两条规则都住在 `resolveSessionBinding` 纯函数里，fixtures 各有锁死用例。
    连带事实：一个 CodeArts 进程只应有一条活行——插件改跟随后旧会话不再心跳，旧行要等 300s
    `codeArtsReportTTL` 才消失，被 `/new` 打断的会话连 idle 都不会发、永远停在 running
    （实测 3 次 `/new` 留下 4 条行）。注册表因此按 pid 收敛（`replacedCodeArtsSessionIds`）。
    全过程见 `docs/codearts-question-cards.md`、决策见 `docs/adr/0018`。

31. **CodeArts 26.11.11 交给插件的 `ctx.client` 没有 `question` 命名空间**（实测 2026-11-20，
    ses_e079c304 / pid 71374）：`question.asked` 时 `typeof ctx.client === "object"` 而
    `ctx.client.question === undefined`，所以"就地作答"不能按二进制的 SDK 类型声明直接写
    `client.question.reply(...)`——那条路在插件 ctx 里根本不存在（二进制里的 `question.list` 是内核
    自己 HTTP 路由的 operationId，不是插件拿到的 client）。同轮 relay 链路正常
    （asked=1、replied=1、`send event-ca -> ok acked`），可排除"事件没到"。
    *Rule*：设计插件侧调用前先 `Object.keys` 把 ctx 表面打一行 diag，别照 SDK 声明或文档写代码；
    第 2 轮探测（`9504ac6`）就是先打 `clientKeys/coreKeys/via/serverUrl` 再决定只读入口。

32. **CodeArts 就地作答的入口 = 插件内 `client._client`，`ctx.serverUrl` 只是名义值**（实测 2026-11-20，
    item 31 的第 2 轮）：`client._client.get({url:"/question"})` 在提问挂起时 **1ms 返回**，挂起那条就在
    里面（`get ok rows=1 pendingInList=true`），没撞上 item 20 的挂起。`ctx.client` 实测 22 个命名空间
    （`_client global project pty config tool instance path vcs session command provider find file app
    mcp lsp formatter tui auth event directory`）——**没有 `question`**，`_client` 才有全套 HTTP 动词。
    `ctx.serverUrl` = `http://localhost:4096/`，但 `lsof -nP -iTCP:4096 -sTCP:LISTEN` 无输出、外部 `curl`
    连不上（两种测法都复核了 ADR 0018 的"不开监听"）：那次 GET 成功是**进程内** fetch 桥，
    所以 app 想自己 POST 是死路，答复必须借插件。
    载荷形状【二进制】：`post({url:"/question/{requestID}/reply", path:{requestID},
    body:{answers:[[label]]}, headers:{"Content-Type":"application/json"}, query:{directory}}`，
    `answers` 是**按问题顺序每问一个字符串数组**（校验原文 `answers must be strings, e.g. [["option1"]]`，
    TUI 自己发的就是这个）。实测还纠正了批次 2 记的载荷：选项是 `{label, description}`，没有 `multiSelect`。
    *Rule*：POST 只在用户真点过卡片之后发（红线 4），`×` 不 POST reject；`question.replied` 一到就放弃
    挂着的连接与任何还没发出的 POST，否则会把用户已经答完的问题再答一次。
    **写路径已按这条规矩实测通过**（2026-11-20 三次真会话提问，`3931254`）：点选项 →
    `question.reply ok … answers=[["是，开始测试"]] in 12ms`，自由文本 → `answers=[["我不想听 我不想听"]] in 9ms`，
    两次都由内核紧接着发布 `question.replied` 证明被接受；点 `×` 那次只有 `question.hold -> nothing`、
    没有任何 POST，TUI 提示仍在（`Answer decision=void`）。全程 0 个 `kernelError`、0 个 timeout、
    3 条 `conn-handled action=question-ca` 0 条重绑。别在这上面再加"重试补发"的逻辑——那等于替用户答题。
    见 `docs/adr/0019`、`docs/codearts-question-answer-entry.md`。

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
| `HANDOFF.md` | Current position + next step only. Rewritten from scratch every session. |
| `GLOSSARY.md` | Domain glossary — the canonical name for each concept (TTL vs hook timeout, jump back vs degrade). |
| `docs/adr/` | Decisions that deviate from the obvious path, with reasons. |
| `docs/known-gaps.md` | Current product gaps — why each is intentionally unfixed. Not a trap list, not a decision log. |
| `CoderIsland/` | App source code (`Agents/`, `HookServer/`, `Views/`, `Window/`, `Usage/`, `Audio/`) |
| `CoderIsland.xcodeproj/` | The actual Xcode project (edit here). No `project.yml` exists. |
| `BUILD.md` | Build instructions (self-signed cert, build, run) |

**Document layering — put knowledge where it survives.**

| Content | Goes to | Why |
|---|---|---|
| Traps, environment facts, red lines | `AGENTS.md §7.1` | Durable, auto-injected, never rewritten |
| Decisions and rejected alternatives | `docs/adr/` | Citable by number, readable by any agent |
| Terms | `GLOSSARY.md` | One name per concept |
| Current position, next step | `HANDOFF.md` | Volatile by design — anything durable written here is lost at the next rewrite |

The repository is the only shared memory: **other agents cannot read the assistant's private
memory**, so a rule that matters to the project must live in one of these files, not in a
session-local note.


## 9. Communication Rules

- Announce what you're about to do before each task
- After each task: list files changed + how to verify
- Ask when unsure — don't guess
- One task at a time — wait for confirmation before continuing
- **Back up before touching a user-level config.** Any read-modify-write of
  `~/.codebuddy/settings.json`, `~/.claude/settings.json` or anything similar starts with
  `cp` into `/tmp/codebuddy-backups/<YYYYMMDD-HHMMSS>/`, and the reply states the path.
  This project already truncated a `settings.json` once and lost every hook; the backup is
  what makes that recoverable. Code-side writes must go through
  `SettingsFileStore.writeValidatedJSON`, never a bare `Data.write`.
- **Changing another tool's own configuration needs the user's consent for that change.** Hooks
  are the expected case, not an exception: receiving an event from another agent normally means
  writing a hook entry into that agent's settings, and without it Coder Island cannot hear the
  agent at all. But the line is consent, not a blanket licence — say which file, which key, what
  will be written, and wait for a yes before touching `~/.codeartsdoer/codearts_cli.json`,
  `~/.workbuddy/settings.json` or anything similar. Permission rules, model settings and
  `trustedDirectories` are decided one change at a time; a hook entry is what the product exists
  to install.
  Every write to such a file still starts with the `cp` backup above, and the reply states the path.
  *Why*: the earlier version banned all edits, which quietly made hook installation impossible.
  The risk was never the intent behind an edit — it was a truncated settings file that lost every
  hook, which is why the backup rule is unchanged.
- **`AGENTS.md` is injected automatically** — do not tell the next session to "read AGENTS.md".
  Point at a section instead (`AGENTS.md §7.1 item 12`). Opening prompts only need to list
  what is *not* auto-loaded: `HANDOFF.md`, the relevant part of `SRS.md`, `docs/`.

## 10. Commit Convention

Format: `<type>(<scope>): <subject in Chinese>`, followed by bullet-only body lines starting with `- `.

- Subject stays 50-72 characters, imperative, no trailing period.
- Write the message to a temp file and use `git commit -F <file>`; verify with `git log -1` (the exit code is not trustworthy here).
- Split commits by nature (code fix vs docs) — never mix them in one commit.
- **Committing on your own is allowed** once a logical unit is complete.
- **Never `git push`, never tag, never merge** — those belong to the user. (A direct instruction
  in the conversation can authorise one specific merge; it does not become a standing rule.)

