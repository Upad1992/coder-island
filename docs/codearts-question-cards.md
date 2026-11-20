# CodeArts 提问不出卡：根因、修复与 `/new` 陷阱（2026-11-20）

> 状态：**已修复并经真会话确认**（新开 CodeArts 会话与 `/new` 之后都能出卡）。
> 就地作答（在卡上点选项）不在本批，见 `docs/adr/0018` §后果 与本文 §5。
> 决策与备选在 `docs/adr/0018`；本文记现象、证据链与验收方法。
>
> 证据标注：**【实测】** = 本机产物 / 日志 / 二进制实际读到；**【推断】** = 由实测推出、尚未跑通。

结论先行：提问不出卡不是被过滤掉了，而是**通道压根没接**——插件收得到 `question.asked`，
但它的 `event` 钩子当时只转发 `session.idle` 与 `session.status`。修完之后又暴露出第二个问题：
`/new` 在同一进程里换的是**顶层会话**，而插件锁死在第一个 `session.created` 上，
于是所有按 `sessionID` 的过滤把新会话整个挡掉。

---

## 1. 现象与证据【实测】

| 观察 | 出处 |
|---|---|
| TUI 弹出带编号选项的提问，Island 无声，行显示 running | 用户截图（图1） |
| 插件事件普查 `question.asked=9 question.replied=9` | `/tmp/coder-island-codearts.log` heartbeat 行 |
| 插件代码只 relay `session.idle` / `session.status` | `coder-island.ts` 的 `event` 钩子 |
| 载荷形状 `question.asked {sessionID, id, questions:[{question, header?, options:[{label}]}]}` | 26.11.11 二进制（`strings` + zod 声明） |
| 结束半 `question.replied` / `question.rejected` 带 `{sessionID, requestID}` | 同上，reducer 里的 `case` |
| TUI 模式无 TCP 监听 | `lsof -iTCP -sTCP:LISTEN -p <codearts pid>` 输出为空 |

## 2. 修复（批次 2）

- 插件：`questionRelay`（纯函数）把三个事件转成 `event-ca` 的
  `QuestionAsked` / `QuestionAnswered` / `QuestionRejected`，带 `tool_use_id` = 问题的 requestID，
  asked 另带 `tool_input.questions`。走 `send`（半关闭）通道，内核不 await 事件钩子，所以不可能卡住工具调用。
- App：`event` 分支里 CodeArts 专属的两段——asked → `attachQuestionCard`（只读 notice 卡），
  answered/rejected → `retireNoticeCards` 按 requestID 精确收卡。复用 CodeBuddy 已有机制，无新结构。
- fixtures：`scripts/codearts-filter.test.ts` 7 条（含"别的会话的问题不转发""asked 没有 id 就不发卡"）。

## 3. `/new` 之后全部哑掉（第二个根因）【实测】

heartbeat 计数直接指认：`sessionId=ses_e07c10294ffe … session.created=2`——同一进程两次创建会话，
插件一次都没跟过去。后果是所有按 `sessionID` 过滤的转发（问题、busy、idle）被挡在门外。

**能不能区分两种新会话**，答案是二进制给的：子会话固定这样创建

```
.create({parentID:"ses_silent", title:"Auto-Memory Extraction", …})
.create({parentID:"ses_silent", title:"Auto-Dream Consolidation", …})
```

——**必带 parentID**；`/new` 的顶层会话不带。于是 `resolveSessionBinding`（纯函数）的规则是：
无 parent 的 `session.created` 一律跟随（首次或 `/new`），带 parent 的永不接管（item 26 的保护一条不丢），
什么都没跟随过时采用正在说话的那个会话。fixtures 7 条锁死，其中两条专门锁"子会话不得接管"。

## 4. 连带修掉的两个行显示问题

1. **旧行滞留**：插件改跟随新会话后，旧会话不再心跳，行要等 `codeArtsReportTTL`（300s）才消失；
   被 `/new` 打断的会话连 idle 都不会发，于是永远停在 running。实测 3 次 `/new` 留下 4 条行。
   修复：注册表按 pid 收敛——同一进程来了新 sessionId 就立刻删旧条目
   （`replacedCodeArtsSessionIds` 纯函数，ParserTests 3 条），行在下一次扫描消失（`sessions.removeAll` 无宽限期）。
2. **问题卡挂着时行仍显示 running**：CodeArts 没有 transcript，busy/idle 只说"这轮在跑/跑完"，
   被问题阻塞时它仍是 busy。修复在视图层：`hasPendingAsk` 与 `hasPendingPermission` 合成
   `needsAttention`，停掉 CometTrail、出橙色 `?`（与 transcript 驱动的 `.waiting` 同字形），
   紧凑条的会话优先级补上"挂着问题卡的会话"一档。按 §7 视图不写测试，靠肉眼验收。

## 5. 验收方法

```bash
uv run scripts/codearts-filter.test.ts        # 插件侧纯函数（bun 仅开发期工具）
uv run scripts/hook-transport-bench.py 200    # 传输层（批次 1 的判据）
```

真会话：重开 CodeArts 进程（插件在进程启动时加载，光 `/new` 不会重载）→ 让它调用提问工具 →
卡片出现；输入 `/new` 再来一次 → 仍出现，且列表里始终只有一条 CodeArts 行、行显示等待而非 running。
日志侧应看到 `session rebind old=… new=… from=session.created` 与 ingress 的
`NoticeCard tool=question` → `Retire … reason=tool-completed`。

## 6. 未解决

- ~~就地作答~~ **已由批次 3 实现并真会话实测**：asked 单问题时插件走 `question-ca` 持连接，
  用户点过的选项才由 `client._client.post` 送进内核。全过程 `docs/codearts-question-answer-entry.md`，
  决策 `docs/adr/0019`，卡片语义已并进 `docs/card-actions.md`。
- 一次问多个问题、以及多选：卡片一次只收一个答案，且 CodeArts 载荷里没有 `multiSelect` 字段，
  所以这两种仍停在只读 + 跳回（`docs/known-gaps.md` CodeArts 一节）。自由文本**不**属于未解决——
  它和选项走同一个 `answers` 形状，真会话实测通过。
