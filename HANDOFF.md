# 交接说明（截至 2026-11-20 晚；批次 1+2 已完成，下一步批次 3 = 就地作答可行性实测）

新会话从这里开始读。长期规则在 `AGENTS.md`（自动注入）；需求 `SRS.md`，术语 `GLOSSARY.md`，
卡片动作 `docs/card-actions.md`，决策 `docs/adr/`（CodeArts 卡量治理 = 0014，ZCode = 0015，
Qoder = 0016，**hook 传输阻塞读 = 0017**，**CodeArts 问题卡只读 = 0018**），
已知缺口 `docs/known-gaps.md`。**本文件只记当前精确位置和下一步落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `fix/codearts-task-card-stuck-running`（worktree `coder-island-codearts-fix/`）。本轮提交：
  `2aefa38`（上轮 idle 修复，非本轮）→ `d2721ef` backlog/request_key → `789656e` **EAGAIN 根因** →
  `3ef7b74` 批次 1 docs → `06373cf` **批次 2 问题卡** → `8e6247e` **`/new` 会话跟随** →
  `12470a3` **旧行收敛** → `34eed55` **行显示等待** → 本条 docs 提交。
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
- 测试状态：`bun scripts/codearts-filter.test.ts` 全绿（本轮新增 7 条 relay + 7 条会话绑定 + 4 条重试）；
  ParserTests 0 失败（本轮新增 4 条 `readAction` + 3 条 `rebindTarget` + 3 条行收敛）。
- 部署状态：`/Applications/Coder Island.app` = 含批次 1+2 的构建，常驻实例 pid 51838（17:40:32 起，
  **不是** `--run-parser-tests` 实例）；`~/.codeartsdoer/plugins/coder-island.ts`、bundle 内副本、仓库
  三者 MD5 一致（`fc2905c0`）。回滚点：`/tmp/ci-app-backups/20261120-174030`（批次 2 行显示前）、
  `…/20261120-173248`（行收敛前）、`…/20261120-172352`、`…/20261120-171309`、`…/fixed-b1b`。
- 可复用的测量工具（已入库）：`scripts/hook-transport-bench.py`（传输层 A/B，自带 app 侧增量与退出码）、
  `scripts/codearts-filter.test.ts`。一次性探针在 `/tmp/ca-probe/`（`nb_probe.swift` 证 O_NONBLOCK 继承、
  `question-card-probe.py` 驱动问题卡、`transport_probe.py` 复现 Bun 时序）。

## 2. 下一步（批次 3：问题卡就地作答，先做可行性实测）

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 0 | **待用户肉眼验收**（本轮最后一改，视图层无测试）：问题卡挂起时该行右侧应是**橙色 `?` 脉冲**而非蓝色彗星，紧凑条应把这个会话显示为需要关注的那个 | `34eed55` | 没确认之前不要把批次 3 当作"批次 2 全部收口" |
| 1 | **可行性实测（非破坏性）**：插件事件上下文里 await `ctx.client.question.list()` 到底能不能返回 | `coder-island.ts` 的 `event` 钩子，`question.asked` 分支后加一段 `Promise.race` + `setTimeout(3000)` + 一行 diag | **绝不调 reply/reject**——那会把用户真正的问题替他答掉。二进制确认有只读端点 `GET /question`（另有 `/question/{id}/reply`、`/question/{id}/reject`）。判据：diag 出现 `probe ok rows=N` = 可用；`probe timeout` = 撞上 item 20 的挂起，就地作答需要换设计（例如改由 `permission.ask` 那种被 await 的钩子承载） |
| 2 | 若可用：asked 时持一条**有界入站连接**，app 把点击结果写回，插件再调 `client.question.reply(requestID, {answers:[[label]]})` | 插件 + `HookServer` 新 action | 用户在 TUI 自己答时要靠 `question.replied` 放弃挂着的连接，否则竞态；红线 4 靠"默认不答"保证 |
| 3 | 若要支持自由文本答案：先量出 TUI 那条"Type your own answer"在内核里的形状 | 二进制 + 实测 | CodeArts 的选项只有 `{label}`，`multiSelect` 也无对应字段 |
| 4 | 顺手观察：批次 1 的结构性遗留——accept 与 handler 共用一条串行队列（`HookServer.swift:21`），backlog 128 只是拉大窗口 | `HookServerSocket.swift` | 真会话若仍有 `-> ask` 残留再做 |
| 5 | 验收通过后合并 stable + 打 tag | —— | **只有用户能做**；worktree 用完可 `git worktree remove` |

批次 3 已钉死的事实（下轮不要重做研究）：

- `question.asked` properties：`{sessionID, id, messageID, callID, toolCallId, questions:[{question, header?, options:[{label}]}], tool?}`
- `question.replied` / `question.rejected` properties：`{sessionID, requestID}`
- 回答入口只有进程内：`client.question.reply(requestID, {answers:[[label]]})` / `client.question.reject(requestID)`；
  `POST /question/{requestID}/reply` 存在但 **TUI 模式无 TCP 监听**，外部打不进去
- 插件 ctx keys 实测：`["client","project","worktree","directory","serverUrl","$"]`
- CodeArts 二进制文本：`strings ~/.codeartsdoer/installers/bin/codearts > /tmp/codearts-strings.txt`
  （683k 行；grep 用 `-oE ".{0,240}"` 开窗，整行是 minified 巨行，BSD grep 的 `{0,N}` 上限 255）。
  **本轮导出的那份还在盘上**（34 MB，对应 26.11.11），二进制没升级就直接复用，别重导
- 问题端点实测存在三个：`GET /question`（只读列表，探测用它）、`/question/{requestID}/reply`、
  `/question/{requestID}/reject`

## 3. 新会话提示词（可直接粘贴）

```
CodeArts 通知卡的两批修复已在 fix/codearts-task-card-stuck-running 完成并验收：
批次 1 传输层 EAGAIN 当 EOF（AGENTS §7.1 item 29 + docs/adr/0017 + docs/codearts-card-delivery.md），
批次 2 问题卡与 /new 会话跟随（item 30 + docs/adr/0018 + docs/codearts-question-cards.md）。
app 与插件都已部署到本机。现在按 HANDOFF.md §2 做批次 3：先只加一条有界探测，实测在插件事件
上下文里 ctx.client.question.reply 能不能真的答复，不改主路径；能用了再设计有界入站连接。
```
