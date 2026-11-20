# ADR 0018：CodeArts 问题卡先做只读（通知 + 跳回），行状态以卡片为证据

日期：2026-11-20　状态：已接受（只读路径真会话已确认；就地作答待批次 3 实测）　证据：`docs/codearts-question-cards.md`

## 背景

CodeArts 的提问只在自己的 TUI 里出现（带编号选项 + 可输入自定义答案）。实测（26.11.11）：

- 内核把问题发布在总线上：`question.asked {sessionID, id, questions:[{question, header?, options:[{label}]}]}`，
  结束半是 `question.replied` / `question.rejected`，都带 `{sessionID, requestID}`
- 插件收得到（一轮普查 `question.asked=9 question.replied=9`），但当时**一条都没转发**，所以 Island 无声
- 答复入口只有进程内的 `client.question.reply(requestID, {answers:[[label]]})` / `.reject(requestID)`；
  TUI 模式**不开 TCP 监听**（`lsof -iTCP -sTCP:LISTEN` 打在 CLI 进程上为空），外部无法直接 HTTP 作答

## 备选与取舍

| 方案 | 结论 |
|---|---|
| App 直接 POST `/question/{id}/reply` | **不可行**。TUI 模式没有监听端口，这条路由只在 server 模式下可达 |
| 一上来就做可点击卡片（插件挂长连接等答复） | **推迟**。需要新增"插件长期持有一条入站连接"的形态，且要现场验证在事件上下文里调 `client.question.reply` 会不会像 item 20 那样挂住 |
| 只读卡 + 跳回（选定） | 复用 CodeBuddy 问题卡已有的 `noticeCards` 机制：`attachQuestionCard(readOnly: true)` 出卡、`retireNoticeCards` 按 `requestID` 精确收卡，app 侧零新结构 |
| 让行状态解析器猜"大概在等人" | **弃**。AgentManager 里那条按耗时推断 "Awaiting permission" 的启发式当初就是被删掉的；卡片存在才是证据 |

## 决策要点

1. **通知与就地作答分两批**，中间插一次可行性实测。失败的最坏结果只是"仍然要回终端点一下"，
   不会出现静默批准（红线 4 靠"什么都不答"这个默认值保证）。
2. **退休只按 `requestID` 配对**，不按会话猜：`question.replied` 带的是 requestID，
   同会话里并行/后续的问题卡必须不受影响（与 item 12/19 同一纪律——宁可不动，不可猜动）。
3. **行状态的证据是卡片，不是 status**。CodeArts 没有 transcript，busy/idle 只说"这轮在跑/跑完"，
   被问题阻塞时它仍是 busy。所以 `hasPendingAsk` 与 `hasPendingPermission` 合成 `needsAttention`，
   在视图层停掉 running 动画、出橙色 `?`（与 transcript 驱动的 `.waiting` 同一字形），
   紧凑条的会话优先级也补上"挂着问题卡的会话"这一档。
4. **子会话与 `/new` 必须分开处理**（同文件 item 30）：转发按 `sessionID` 过滤，
   但插件要跟随无 parent 的新顶层会话。

## 后果

- 正面：`/new` 前后提问都能出卡；卡片挂起期间行不再显示"还在干活"；旧会话的行被立即收掉。
- 已知代价：问题卡不能就地作答（批次 3）；`/new` 后旧行虽被注册表收敛，但如果用户同时开两个
  CodeArts 进程（不同 pid），仍是两条行——这是设计意图。
