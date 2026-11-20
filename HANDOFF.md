# 交接说明（截至 2026-11-20 晚；批次 1+2 已验收收口，批次 3 就地作答已实现并部署，差真会话第一次测量）

新会话从这里开始读。长期规则在 `AGENTS.md`（自动注入）；需求 `SRS.md`，术语 `GLOSSARY.md`，
卡片动作 `docs/card-actions.md`，决策 `docs/adr/`（CodeArts 卡量治理 = 0014，ZCode = 0015，
Qoder = 0016，**hook 传输阻塞读 = 0017**，**CodeArts 问题卡只读 = 0018**，
**CodeArts 就地作答入口 = 0019 + `docs/codearts-question-answer-entry.md`**），
已知缺口 `docs/known-gaps.md`。**本文件只记当前精确位置和下一步落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `fix/codearts-task-card-stuck-running`（worktree `coder-island-codearts-fix/`）。本轮提交：
  `2aefa38`（上轮 idle 修复，非本轮）→ `d2721ef` backlog/request_key → `789656e` **EAGAIN 根因** →
  `3ef7b74` 批次 1 docs → `06373cf` **批次 2 问题卡** → `8e6247e` **`/new` 会话跟随** →
  `12470a3` **旧行收敛** → `34eed55` **行显示等待（用户已肉眼验收）** → `d9a822a`+`21b53db` 批次 2 入档 →
  `fc9e3ff` **探测第 1 轮** → `bcfed6e` docs → `9504ac6` **探测第 2 轮（记 ctx.client 表面）** →
  `093eb2a` docs（item 31）→ `f413c7f` docs（ADR 0019 + 探测文档 + item 32）→ `3931254` **批次 3 步骤 2 就地作答实现** → 本条 docs 提交。
- 任务来源【用户报】：CodeArts 在 TUI 内弹提问（图1）或权限问询（图2）时 Island 不弹卡、行停 running，
  只有少数情况弹卡（图3）。批准分 3 批按序执行：① 权限卡投递可靠性 ② 问题转成卡片 ③ 问题就地作答。
- **批次 1 已验收**（A/B 各 200 次「connect→0–80ms 随机间隔→写」：修复前 `1 acked / 198 EPIPE /
  conn-drop 201`，修复后 `200 acked / conn-drop 0`）。第一假设"backlog 太小"被推翻，真因是 accepted fd
  继承 `O_NONBLOCK`、`EAGAIN` 被当 EOF。事实 `AGENTS §7.1 item 29`，全过程
  `docs/codearts-card-delivery.md`，决策 `docs/adr/0017`。
- **批次 2 已验收**（用户真会话确认：新开会话与 `/new` 之后都能出卡）。两个根因：① 插件的 `event` 钩子
  当时根本不 relay `question.asked`；② `/new` 在同一进程创建**顶层新会话**，而插件锁死在第一个
  `session.created`，于是所有按 `sessionID` 过滤的转发把新会话整个挡掉。区分依据（子会话必带
  `parentID:"ses_silent"`）来自二进制。事实 `AGENTS §7.1 item 30`，全过程
  `docs/codearts-question-cards.md`，决策 `docs/adr/0018`。
- 连带修掉两个行显示问题：`/new` 后旧行滞留（注册表按 pid 收敛，`replacedCodeArtsSessionIds`）；
  问题卡挂起时行仍显示 running（视图层 `needsAttention = hasPendingPermission || hasPendingAsk`，
  停 CometTrail、出橙色 `?`）。
- **批次 3 步骤 2 已实现并部署，等第一次真会话测量**（`3931254`）。一问一-卡可作答：asked 只有一个
  问题且带 requestID → 插件走 `request("question-ca", …)` 持连接有界等待；点选项 → 答复体
  `{"answers":[[label]]}` → 插件 `client._client.post("/question/{requestID}/reply")`。多问题、无 id、
  解析不出、`×`、TTL、关掉通知六种情况一律不发 POST（红线 4）；`question.replied` 到 → 按 requestID
  退休那条连接。全过程与落成形状 `docs/codearts-question-answer-entry.md` §5，决策
  `docs/adr/0019`，卡片语义已写进 `docs/card-actions.md` §2/§3/§5/§6。
- 测试状态：ParserTests **83/83**（本轮新增 6 条：CodeArts 答复体、空答复不作答复、Claude 形状未变、
  `×` 分叉、`question-ca` 早期派发、其余动作仍等 EOF）；`bun scripts/codearts-filter.test.ts` 全绿
  （本轮新增 14 条：`questionAskMode` 4 条 + `questionAnswersToPost` 10 条）。
  探测第 1 轮的沙箱驱动脚本随探测代码一起失效，不要再跑 `driver2.mjs`（它依赖已删除的 `probe2`）。
- 部署状态：`/Applications/Coder Island.app` = 含批次 1+2 的构建 + 批次 3 探测插件（注释已改到
  "四件事"）+ 步骤 2 实现；仓库 / bundle / `~/.codeartsdoer/plugins/coder-island.ts` 三处 MD5 一致
  （`c7d73d96`），app 也换了：`codesign -v` 通过。
  **常驻实例现在是 pid 4717**（18:28 起，从 `/Applications` 启动，**不是** `--run-parser-tests` 实例）。
  跑 ParserTests 必须先停常驻实例（`AGENTS §7.1 item 1/23`：测试实例会接管 hook.sock），
  跑完 `pkill` + `rm hook.sock` + `open` 重装版，再用
  `uv run scripts/hook-transport-bench.py 200` 复核传输：`200 acked / conn-drop 0`。
  回滚点：`/tmp/ci-app-backups/20261120-182821`（步骤 2 之前 = 只读探测版 app + 插件）、
  `…/20261120-181138`、`…/20261120-180241`（第 2 轮探测之前 = 第 1 轮 no-list 现场）、
  `…/20261120-175440`（批次 3 探测之前）、`…/20261120-174030`（批次 2 行显示前）、
  `…/20261120-173248`（行收敛前）、`…/20261120-172352`、`…/20261120-171309`、`…/fixed-b1b`。
  测量基线：步骤 2 部署完成时 `/tmp/coder-island-codearts.log` 共 **146552** 行（这之后的
  `question.hold` / `question.reply` 才是新路径的产物；`question.probe*` 那批行属于已删除的探测）。
- 可复用的测量工具（已入库）：`scripts/hook-transport-bench.py`（传输层 A/B，自带 app 侧增量与退出码）、
  `scripts/codearts-filter.test.ts`。一次性探针在 `/tmp/ca-probe/`（`nb_probe.swift` 证 O_NONBLOCK 继承、
  `question-card-probe.py` 驱动问题卡、`transport_probe.py` 复现 Bun 时序）。

## 2. 下一步（批次 3：实现已部署，差真会话的第一次就地作答测量）

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 0 | ~~待用户肉眼验收~~ **已确认符合预期**（2026-11-20 晚）：橙色 `?` 取代彗星、紧凑条同样纳入问题卡 → 批次 2 收口 | `34eed55` | |
| 1 | ~~可行性实测~~ **两轮测完，结论可用**；探测代码已随步骤 2 删除 | `9504ac6` → 删于 `3931254` + `docs/codearts-question-answer-entry.md` + `docs/adr/0019` | 现场：`question.probe no-list hasQuestion=undefined`（ctx.client 没有 question 命名空间）→ 改走 `client._client.get({url:"/question"})` 后 1ms 返回、挂起那条就在列表里。`serverUrl=http://localhost:4096/` **是名义值**：`lsof -nP -iTCP:4096 -sTCP:LISTEN` 无输出、外部 `curl` 连不上【实测】，所以 app 直连这条路确认死，答复必须借插件 |
| 2 | **就地作答已实现并部署，等真会话的第一次测量**（**这是测试**：必须落在一个允许被答掉的问题上） | `3931254`：插件 `coder-island.ts`（`questionAskMode` / `questionAnswersToPost` / `postQuestionAnswer`）+ `HookServer.swift`（`case "question-ca"`、`buildAskReplyBody`、`buildAskCancelBody`）+ `HookServerSocket.swift`（`pluginHeldActions`） | 三条硬约束都落了地：① 默认不答（六种结尾全回 `{}`，`questionAnswersToPost` 认不得就不发）；② `question.replied` → 按 requestID 退休那条连接；③ `×` 对 CodeArts 是作废不是 reject。测量判据：diag 出现 `question.reply ok id=que_… answers=[["…"]]` 且**没有** `kernelError=` ＋ TUI 那份提示消失 ＋ heartbeat 计数 `question.replied` +1。`kernelError=` = 载荷形状不对（`answers` 的层序）；`question.reply timeout`（5s）= 写操作在此上下文不返回，改设计由被 await 的钩子承载；`question.hold -> nothing` 出现在用户明明点了 = 连接/卡片配错线，查 `rebindTarget` 与退休路径 |
| 3 | 自由文本答案：**代码已经支持，缺一次实测** | 卡片那条自定义输入框 → `answerAsk` → `{"answers":[["输入文本"]]}` | TUI 自己发的就是同一个形状（`answers` 每问一个字符串数组，实测选项还带 `description`、载荷里**没有** `multiSelect`），所以不必再改代码；下一步测量顺手让用户在输入框里打字而不是点选项，就能把这条也钉死。多选仍是缺口：CodeArts 载荷没有 `multiSelect`，卡片一次只收一个答案 |
| 4 | 顺手观察：批次 1 的结构性遗留——accept 与 handler 共用一条串行队列（`HookServer.swift:21`），backlog 128 只是拉大窗口 | `HookServerSocket.swift` | 真会话若仍有 `-> ask` 残留再做 |
| 5 | 验收通过后合并 stable + 打 tag | —— | **只有用户能做**；worktree 用完可 `git worktree remove` |

批次 3 已钉死的事实（下轮不要重做研究）：

- `question.asked` properties：`{sessionID, id, messageID, callID, toolCallId, questions:[{question, header?, options:[{label, description}]}], tool:{messageID, callID}}`
  （`description` 与 `tool` 是第 2 轮真会话 `raw=` 里实测到的，批次 2 记的更窄）
- `question.replied` / `question.rejected` properties：`{sessionID, requestID}`；asked 侧的 requestID 字段名是 `id`
- 答复入口（实测可用的是只读那一半）：`client._client.get({url:"/question", query:{directory}})` → `{data:[…]}`；
  写的一半逐字段取自二进制：`client._client.post({url:"/question/{requestID}/reply", path:{requestID},
  body:{answers:[[label]]}, headers:{"Content-Type":"application/json"}, query:{directory}})`
- **插件 ctx 里没有 `client.question`**（第 1 轮实测）；`ctx.client` 实测 22 个命名空间：
  `_client global project pty config tool instance path vcs session command provider find file app mcp lsp formatter tui auth event directory`
- `ctx.serverUrl=http://localhost:4096/` 是名义值：`lsof` 无 4096 监听、外部 `curl` 连不上【实测】→ app 不能直连
- 插件 ctx keys 实测：`["client","project","worktree","directory","serverUrl","$"]`
- CodeArts 二进制文本：`strings ~/.codeartsdoer/installers/bin/codearts > /tmp/codearts-strings.txt`
  （683k 行；grep 用 `-oE ".{0,240}"` 开窗，整行是 minified 巨行，BSD grep 的 `{0,N}` 上限 255）。
  **本轮导出的那份还在盘上**（34 MB，对应 26.11.11），二进制没升级就直接复用，别重导
- 问题端点实测存在三个：`GET /question`（只读列表，探测用它）、`/question/{requestID}/reply`、
  `/question/{requestID}/reject`

## 3. 新会话提示词（可直接粘贴）

```
CodeArts 通知卡：批次 1（传输层 EAGAIN 当 EOF，AGENTS §7.1 item 29 + docs/adr/0017）与批次 2
（问题卡 relay、/new 会话跟随、行显示等待；item 30 + docs/adr/0018 +
docs/codearts-question-cards.md）都已验收收口。批次 3 可行性实测结论是"可用"（item 31：插件 ctx 没有
client.question；item 32：改用 client._client，只读 GET 实测 1ms 返回；serverUrl 是名义值、外部打不进，
全过程 docs/codearts-question-answer-entry.md，决策 docs/adr/0019），就地作答也已实现并部署（3931254：
question-ca 有界持连接 + 可点卡 + 插件 POST /question/{requestID}/reply；六种结尾一律不答 = 红线 4；
× 对 CodeArts 是作废不是 reject；探测代码已删）。ParserTests 83/83、插件 fixtures 全绿、
transport bench 200/200 acked。现在只差**真会话的第一次测量**，而且它必须落在一个说清了"这是测试"的
提问上——判据与失败出路见 HANDOFF §2 步骤 2/3。不要为了一次通过而放宽 questionAnswersToPost 的校验。
```
