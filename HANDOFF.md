# 交接说明（截至 2026-11-20 晚；批次 1+2 已验收收口，批次 3 的第 1 步探测已部署、等真会话的一条 diag）

新会话从这里开始读。长期规则在 `AGENTS.md`（自动注入）；需求 `SRS.md`，术语 `GLOSSARY.md`，
卡片动作 `docs/card-actions.md`，决策 `docs/adr/`（CodeArts 卡量治理 = 0014，ZCode = 0015，
Qoder = 0016，**hook 传输阻塞读 = 0017**，**CodeArts 问题卡只读 = 0018**），
已知缺口 `docs/known-gaps.md`。**本文件只记当前精确位置和下一步落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `fix/codearts-task-card-stuck-running`（worktree `coder-island-codearts-fix/`）。本轮提交：
  `2aefa38`（上轮 idle 修复，非本轮）→ `d2721ef` backlog/request_key → `789656e` **EAGAIN 根因** →
  `3ef7b74` 批次 1 docs → `06373cf` **批次 2 问题卡** → `8e6247e` **`/new` 会话跟随** →
  `12470a3` **旧行收敛** → `34eed55` **行显示等待（用户已肉眼验收）** → `fc9e3ff` **批次 3 只读探测第 1 轮** →
  `bcfed6e` docs → `9504ac6` **探测第 2 轮（记 ctx.client 表面）** → 本条 docs 提交。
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
  探测本身**不写 fixture**（没有解析逻辑，§7 也不要求），改在沙箱副本用驱动脚本实测：
  `cd /tmp/ca-probe/probe-logic && for s in coreget wrapper hang qlist empty; do bun driver2.mjs $s; done`
  再看 `probe3.log`——副本用自己的 diag 日志和死 socket，所以不会往常驻 app 塞合成卡。
- 部署状态：`/Applications/Coder Island.app` = 含批次 1+2 的构建 + 批次 3 探测第 2 轮插件；仓库 /
  bundle / `~/.codeartsdoer/plugins/coder-island.ts` 三处 MD5 一致（`4790358c`）。常驻实例仍是
  pid 51838（17:40:32 起，**不是** `--run-parser-tests` 实例）：两轮都只改插件资源文件、Swift 源码
  零改动，所以没重启 app，CodeArts 侧重开即生效。
  回滚点：`/tmp/ci-app-backups/20261120-180241`（第 2 轮探测之前 = 第 1 轮 no-list 现场）、
  `…/20261120-175440`（批次 3 探测之前）、`…/20261120-174030`（批次 2 行显示前）、
  `…/20261120-173248`（行收敛前）、`…/20261120-172352`、`…/20261120-171309`、`…/fixed-b1b`。
  测量基线：第 2 轮部署时 `/tmp/coder-island-codearts.log` 共 146189 行，尾行存在
  `/tmp/ci-app-backups/20261120-180241/diag-log-tail-before-deploy.txt`；判定只看这行之后的
  `question.probe2` 行。第 1 轮的 `question.probe no-list` 在 146096 行之后第 9 行，全库 `question.probe`
  计数此前为 0，所以任何探测行都是本轮产物，不会与旧日志混淆。
- 可复用的测量工具（已入库）：`scripts/hook-transport-bench.py`（传输层 A/B，自带 app 侧增量与退出码）、
  `scripts/codearts-filter.test.ts`。一次性探针在 `/tmp/ca-probe/`（`nb_probe.swift` 证 O_NONBLOCK 继承、
  `question-card-probe.py` 驱动问题卡、`transport_probe.py` 复现 Bun 时序）。

## 2. 下一步（批次 3：问题卡就地作答，先做可行性实测）

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 0 | ~~待用户肉眼验收~~ **已确认符合预期**（2026-11-20 晚）：橙色 `?` 取代彗星、紧凑条同样纳入问题卡 → 批次 2 收口 | `34eed55` | |
| 1 | **可行性实测：第 1 轮出负向结果，第 2 轮探测（`9504ac6`）已部署，等真会话** | `coder-island.ts` 的 `probeQuestionApi` | **第 1 轮结论【实测 2026-11-20，ses_e079c304 pid 71374】**：`question.probe no-list` —— `ctx.client` 是对象、`ctx.client.question` 是 `undefined`，步骤 2 原设计（event 钩子里 `client.question.reply`）在这版插件 ctx 上不可用。同轮 relay 正常（asked=1、replied=1、`send event-ca -> ok acked`），所以问题卡这条链本身没问题。**第 2 轮**：`probe2 surface` 同步打 `clientKeys/coreKeys/via/serverUrl`（不 await），再按 `question.list → _client.get → client.get` 择优走内核自己那条只读 `GET /question`。判据：`get ok rows=N pendingInList=true raw={…}` = 有只读入口，`raw` 里就是 requestID 现场；`get timeout` / `get threw …` / `get skipped no-request-method` = 插件侧连只读都打不开，就地作答只能换设计（由被 await 的 `permission.ask` 承载，或停在批次 2 的 notify+jump）。五态已在 `/tmp/ca-probe/probe-logic/` 沙箱实测（独立日志 + 死 socket，不碰常驻 app） |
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
CodeArts 通知卡：批次 1（传输层 EAGAIN 当 EOF，AGENTS §7.1 item 29 + docs/adr/0017）、
批次 2（问题卡 relay 与 /new 会话跟随，item 30 + docs/adr/0018 + docs/codearts-question-cards.md，
含 34eed55 行显示）都已验收收口。批次 3 第 1 步的有界只读探测已写好并部署（fc9e3ff，
插件 MD5 456a821e，三处一致）。现在读 /tmp/coder-island-codearts.log 里的 `question.probe` 行判定：
ok rows=N pendingInList → 就地作答可行，按 HANDOFF §2 步骤 2 设计有界入站连接 + reply；
timeout / no-list → 撞 item 20，改设计（由被 await 的 permission.ask 承载答复）。
不要在这一步调用 reply/reject。
```
