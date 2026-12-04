# 交接说明（2026-12-04 更新：见 §0；其余 CodeArts 段落截至 2026-11-20）

## 0. 2026-12-04 · 分支 `fix/bug`：Claude 卡片在 TUI 作答后不再滞留到 TTL

- 现象【用户报】：Claude 发权限通知后，在 TUI 里点「允许」，Island 的权限卡不消失。
- 根因：`PermissionRequest` 不带 `tool_use_id`（2.1.332 的 zod schema 复核仍无），终端作答也不会
  杀掉 hook 子进程 → 卡片只能等 TTL。用户当时 TTL = 300s，所以最长挂 5 分钟。ADR 0006 已记为缺口。
- 修法：`PreToolUse` 与 `PermissionRequest` 是同一次调用、同秒到达且 `tool_input` 一致
  （11/24 以来 33/33），无 id 时按「同 session + 同 tool_name + 规范化 tool_input」唯一命中继承；
  之后 `PostToolUse` 走既有精确匹配撤卡。权限卡与 AskUserQuestion 卡都覆盖；多候选视为无证据，退回 TTL。
- 仍未修：终端点拒绝、Esc 中断（无任何事后信号；`PermissionDenied` hook 只对 auto mode 分类器拒绝触发）。
- 验收：ParserTests 93/93（+5 条 id 继承规则、+4 条 statusLine 链式规则）；真会话 08:03:43
  TUI 点 Yes → 同秒 `Retire reason=tool-completed age=0s`。
- 同时修掉 statusLine 链接断掉的 bug：`createHookScripts` 每次启动把包装脚本重写成「不转发」版本，
  而 `registerInClaudeSettings` 看到 `settings.statusLine` 是我们自己的就跳过重建链，导致用户原有的
  `~/.claude/statusline-command.sh`（上下文/token 用量）从某次重启后失效。现在每次启动都按
  「现有命令 → 已保存链目标」重新决定并重写包装脚本（用户新改的 statusLine 优先）。
  实测：示例 payload 经包装脚本输出用户格式化行，同时 `claude-rl.json` 照常写入。
- 文档：`docs/adr/0006` 追加「修订 2026-12-04」；`docs/known-gaps.md` 首条改写。
- 部署：`/Applications/Coder Island.app` 已替换为带这两个修复的 Debug 构建（`codesign -v` 通过，
  可执行文件与 DerivedData 产物 md5 一致），常驻实例 pid 19837 正常监听 `hook.sock`。
  备份：`/tmp/ci-app-backups/20261204-160818`（权限修复前）、`…/20261204-162054`（statusLine 修复前）。
  跑测试实例会接管 `hook.sock`：先停常驻实例，跑完 `pkill` 测试实例 + `rm hook.sock` + `open`
  重装版（本轮已照此执行）。

# 以下为 CodeArts 交接（截至 2026-11-20 深夜；三批修复已合并进 stable 并打 tag `v0.14-codearts-answer`）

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
  `093eb2a` docs（item 31）→ `f413c7f` docs（ADR 0019 + 探测文档 + item 32）→ `3931254` **批次 3 步骤 2 就地作答实现** →
  `68dd2f3` docs（卡片语义与缺口）→ `172ce14` docs（三次实测结论 + item 32 改写）→ `c83c301` docs（验收收口）→ 本条 docs 提交。
  **合并与发布**：`stable` = `76c158b`（`--no-ff` 合并提交，`git diff --stat fix/… stable` 为空 = 已验证的树与 stable 完全一致），
  注释标签 `v0.14-codearts-answer` 指向它。合并是在 stable 自己的 worktree
  `~/Workspace/IndependentProject/coder-island/` 里做的（那边只有未跟踪的 `.codeartsdoer/`，没被碰）。
  **没有 push**：`stable` 没有上游，`origin` = 用户 fork，是否推由用户决定。
  记下这段合并实况的提交本身后来 cherry-pick 进了 stable（`802f9f6` → stable 上的 `677d387`），
  所以两边交接文件说的是同一件事；标签仍停在合并提交上，纯文档不进发布标签。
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
- **批次 3 已实现、真会话实测通过并用户验收**（`3931254`，用户跑了三次提问 + 肉眼确认卡面）。
  一问一卡可作答：
  asked 只有一个问题且带 requestID → 插件走 `request("question-ca", …)` 持连接有界等待；点选项 →
  答复体 `{"answers":[[label]]}` → 插件 `client._client.post("/question/{requestID}/reply")`。
  实测三次分别是 `question.reply ok … answers=[["是，开始测试"]] in 12ms`（点选项）、
  `… answers=[["我不想听 我不想听"]] in 9ms`（自由文本，步骤 3 因此一并验掉）、
  点 `×` 只有 `question.hold -> nothing` + app 侧 `Answer decision=void`，没有任何 POST。
  内核每次都紧接着发 `question.replied` 证明答案被接受；0 `kernelError`、0 timeout、0 重绑。
  六种不答结尾（`×`/TTL/关通知/解析不出/多问题/无 id）都不发 POST（红线 4）。全过程
  `docs/codearts-question-answer-entry.md` §5，决策 `docs/adr/0019`，卡片语义在
  `docs/card-actions.md` §2/§3/§5/§6。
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

## 2. 下一步（批次 1/2/3 全部验收并已进 `stable` = `76c158b` + tag `v0.14-codearts-answer`）

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 0 | ~~待用户肉眼验收~~ **已确认符合预期**（2026-11-20 晚）：橙色 `?` 取代彗星、紧凑条同样纳入问题卡 → 批次 2 收口 | `34eed55` | |
| 1 | ~~可行性实测~~ **两轮测完，结论可用**；探测代码已随步骤 2 删除 | `9504ac6` → 删于 `3931254` + `docs/codearts-question-answer-entry.md` + `docs/adr/0019` | 现场：`question.probe no-list hasQuestion=undefined`（ctx.client 没有 question 命名空间）→ 改走 `client._client.get({url:"/question"})` 后 1ms 返回、挂起那条就在列表里。`serverUrl=http://localhost:4096/` **是名义值**：`lsof -nP -iTCP:4096 -sTCP:LISTEN` 无输出、外部 `curl` 连不上【实测】，所以 app 直连这条路确认死，答复必须借插件 |
| 2 | ~~就地作答实现 + 第一次测量~~ **已实现且真会话实测通过**（用户三次提问：点选项 / 自由文本 / 点 `×`） | `3931254`：插件 `coder-island.ts`（`questionAskMode` / `questionAnswersToPost` / `postQuestionAnswer`）+ `HookServer.swift`（`case "question-ca"`、`buildAskReplyBody`、`buildAskCancelBody`）+ `HookServerSocket.swift`（`pluginHeldActions`） | 三条硬约束都验到了：① 点选项才 POST（`question.reply ok … answers=[["是，开始测试"]] in 12ms`，0 `kernelError`、0 timeout、0 重绑）；② 内核每次紧接着发 `question.replied`，答案确被接受；③ 点 `×` 只有 `question.hold -> nothing` + app 侧 `Answer decision=void`，什么都没发。**用户已肉眼验收（2026-11-20 深夜）：选项可点、点完 TUI 那份提示立即消失、`×` 之后问题仍留在 TUI 等自己答——三次全部符合预期** |
| 3 | ~~自由文本答案~~ **顺带实测通过**：它和选项走同一个 `answers` 形状，代码没为它单独改过 | 卡片自定义输入框 → `answerAsk` → `{"answers":[["我不想听 我不想听"]]}`（9ms） | 剩下的只是 CodeArts 载荷本身没有 `multiSelect`，所以没有多选可支持（`docs/known-gaps.md`） |
| 3b | ~~多问题要不要可作答~~ **用户已决定：保持只读 + 跳回，不改代码**（2026-11-20 深夜） | `questionAskMode` 的 `notify` 分支 | 这是产品决定而不是实现疏漏：卡片一次只收一个答案，多问退回批次 2 的行为，可用且不误导。理由已写进 `docs/known-gaps.md`；将来若要改，先重开决定再动 `AskCardSwiftUI` |
| 4 | 顺手观察：批次 1 的结构性遗留——accept 与 handler 共用一条串行队列（`HookServer.swift:21`），backlog 128 只是拉大窗口 | `HookServerSocket.swift` | 真会话若仍有 `-> ask` 残留再做 |
| 5 | ~~合并 stable + 打 tag~~ **已完成**（用户 2026-11-20 深夜当面授权并指定就做这一件）：`stable` = `76c158b`，注释标签 `v0.14-codearts-answer` | `~/Workspace/IndependentProject/coder-island/` | 剩下的只有两件可选：① 是否 `git push origin stable v0.14-codearts-answer`（stable 目前没有上游，push 归用户）；② worktree 收尾：本目录已无未提交内容，可以 `git worktree remove`，但**先确认没有别的会话还在这里跑** |

批次 3 已钉死的事实（下轮不要重做研究）：

- `question.asked` properties：`{sessionID, id, messageID, callID, toolCallId, questions:[{question, header?, options:[{label, description}]}], tool:{messageID, callID}}`
  （`description` 与 `tool` 是第 2 轮真会话 `raw=` 里实测到的，批次 2 记的更窄）
- `question.replied` / `question.rejected` properties：`{sessionID, requestID}`；asked 侧的 requestID 字段名是 `id`
- 答复入口两半都实测可用：只读 `client._client.get({url:"/question", query:{directory}})` → `{data:[…]}`（1ms）；
  写 `client._client.post({url:"/question/{requestID}/reply", path:{requestID},
  body:{answers:[[label]]}, headers:{"Content-Type":"application/json"}, query:{directory}})`
  ——真会话点选项 12ms、自由文本 9ms 返回，内核随即发布 `question.replied`【实测】。`reject` 那条我们**不用**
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
CodeArts 通知卡这条线已经整段收口：三批全部真会话实测通过、用户验收、合并进 stable（= 76c158b）
并打好注释标签 v0.14-codearts-answer。批次 1 传输层把 EAGAIN 当 EOF（AGENTS §7.1 item 29 + ADR 0017），
批次 2 问题卡 relay 与 /new 会话跟随（item 30 + ADR 0018），批次 3 就地作答（item 31/32 + ADR 0019：
插件 ctx 没有 client.question，改用 client._client；点选项 12ms、自由文本 9ms 实测过，× 只作废不 POST）。
多问题一次问完保持只读 + 跳回是用户决定，不是待修项（docs/known-gaps.md）。
注意：合并与标签的实况写在 §1 与 §2 步骤 5，两边都有（fix 分支上是 `802f9f6`，cherry-pick 到
stable 后是 `677d387`）。**不要重做合并，也不要再打一次 tag**：`v0.14-codearts-answer` 指向合并提交
`76c158b`，它后面的纯文档提交不属于这个发布标签，这是有意的。push 归用户（stable 目前没有上游）。
如果要开新战场，从 SRS.md §13 的待办或 docs/known-gaps.md 里挑，别顺手改 §2 第 4 行那条可选观察
（accept 与 handler 共用串行队列）——它只在真会话又出现 `-> ask` 残留时才值得动。
```
