# 卡片只在「一对一因果证据」或「失去可答复性」时消失

一条待决请求的结束只有两种：**答复**（用户给出决定并回传）与**作废**（请求失去可答复性，
不产生决定）。判定「作废」的证据必须是直接的：TTL 到期、请求所对应那次工具调用确实完成
（`tool_use_id` 精确匹配）、或发请求的进程已经不在了。任何「agent 有了新进展」的间接信号
都不构成作废理由——这正是本次要修掉的 bug。

## 为什么推翻旧做法（2026-10-21，measured）

旧实现把 `PostToolUse` / `PostToolUseFailure` / `Stop` / `StopFailure` / `UserPromptSubmit`
一律当作「用户已在终端答完」，回调 `onSessionPromptsResolved` 撤掉该会话**全部**卡片
（`AgentManager.swift:224-233`）。它有两个问题：

1. **信号与结论无因果关系。** 并行工具调用中，另一个工具完成会触发 `PostToolUse`；子 agent
   结束时 `Stop` 也带同一个 session id。两者都能撤掉一张还在等答案的卡。实测症状：多选
   提问卡出现 4 秒后自己消失。
2. **撤的只是 UI。** `dismissPendingsForResolvedSession`（`NotchWindow.swift:798-815`）只从
   两个数组里移除卡片，`HookServer.pendingRequests` 与那条 socket 连接原封不动——helper
   继续阻塞、CLI 继续等待，直到 TTL 才被回复。于是「卡没了」和「请求结束了」是两件事，
   而代码把它们当成了一件。

## 关键实测：断连不等于「用户答完了」

原计划（HANDOFF §8.0）假设「用户答完 → CLI 解掉 hook 调用 → 我们那条 socket 断开」。
二进制调用点证明这在中断场景下**不成立**：

- **Claude Code 2.1.304**：hook 进程包装类的 kill 守卫为
  `if(reason==="interrupt" …) return; this.kill()`。Esc（`interrupt`）**不杀**；
  只有 `user-cancel`（SIGINT）与 `shutdown` 才 SIGTERM→SIGKILL。
- **CodeBuddy 2.167.0**：hook pid 只登记进一个全局 Set，那个 Set 的 kill 只在 `process.exit`
  补丁里调用；执行器内唯一的 `kill` 是超时与 stdin 写失败。

所以「对端进程死亡」能回答的是「**这个 agent 还活着吗**」，不是「**用户答完了吗**」。
它仍然值得接——覆盖 agent 退出、Ctrl-C、终端被关——但不是答案的主要来源。

## 采用的四类证据

| 证据 | 结局 | 实现 |
|---|---|---|
| 用户点了按钮 / 勾选并提交 | 答复 | 现有 `respondToPermission` / `respondToAsk` |
| TTL 到期 | 作废 | 现有 `sweepExpiredRequests` |
| 该请求对应的工具调用完成（`tool_use_id` 相同） | 作废 | 新增，**严格正向匹配**，id 不同一律忽略 |
| 对端进程消失（**仅权限卡**） | 作废 | 新增，`getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID)` 在 `accept` 时取 pid，清扫时 `ENOTCONN` 即判死 |

**「对端消失」只对权限卡成立（2026-10-21 修正）。** 它证明的是「没人能通过我们这条 socket
作答」，而不是「这个问题已经不存在了」。权限请求上两者等价——我们是唯一通道；提问上不等价：
答案由 CLI 自己的提问 UI 承载，那个 UI 可以比我们的 hook 子进程活得久。实测反例：一张提问卡
在 18 秒时被 `peer-gone` 撤掉，而 CLI 仍在等用户作答（用户没点过任何东西，另一个 bark hook
同时还在提示「等待回复」）。所以提问卡只认「答复」与「TTL」。

`LOCAL_PEERPID` 实测可用（macOS 15.8.1，`sys/un.h:89`）：accept 后即可取到对端 helper 的
pid；对端死后同一调用立刻返回 `-1 / ENOTCONN(57)`；客户端 `shutdown(SHUT_WR)` 之后仍成功
——因此它绕开了「`recv` 返回 0 既可能是半关闭也可能是真死」这个歧义（两种情况的 recv 实测
完全相同）。

## 平台不对称：Claude Code 拿不到关联 id（2026-10-21，measured）

`tool_use_id` 匹配对 **CodeBuddy 成立、对 Claude Code 不成立**：

- **CodeBuddy 2.167.0**：`PermissionRequest` 与 `PostToolUse` 都带 `tool_use_id`，且是同一个值
  （运行时同一个变量同时赋给 `call_id` 和 `tool_use_id`）。实测 transcript 里该值等于那次
  function_call 的 `callId`。可以精确匹配。
- **Claude Code 2.1.304**：`PostToolUse` 带 `tool_use_id`，但 `PermissionRequest` **不带**。
  三重确认：二进制里的 Zod schema（`@216916487` 只有 `tool_name` / `tool_input` /
  `permission_suggestions` / `mcp_server`）、运行时构造点（`@227227909`）、以及本机
  `hook-payloads.log` 里 14 条 Claude `PermissionRequest` 全部没有该字段。

⚠️ **Claude Code 自带的 settings schema 描述写的是「Input to command is JSON with tool_name,
tool_input, and tool_use_id」，与实际运行时不符**。这又一次印证 AGENTS.md §7.2：以运行时为准。
（CodeBuddy 的类型声明同样滞后——只声明 `tool_use_id` 没声明 `call_id`，而运行时两个都有。）

因此本次实现 (c) 是**按字段存在与否自然分叉**，不写平台判断：待决请求在插入时取
`tool_use_id ?? call_id`，取不到就是 nil，则该卡永远不会被 (c) 作废。效果是 CodeBuddy 拿到
(c)，Claude Code 暂时只有 (d) 与 TTL。

将来若要让 Claude 也拿到 (c)，只有两条路，都不精确，本次不做：

1. **PreToolUse 中转**：Claude 的 `PreToolUse` 带 `tool_use_id`，而本项目已经挂了这个 hook
   （`HookInstaller.eventHookNames`），在它到达时记下 id，等 `PermissionRequest` 到达时按
   `tool_name` + `tool_input` 继承。风险：同一个 session 内相同 `tool_input` 会重复（实测某条
   `pnpm add -g figlet` 在一个 session 里出现 3 次），并行调用时可能把 id 配给错的卡——
   结果是「撤错一张、留错一张」，正是本次要消灭的那类错误。
2. **读 `transcript_path`**：payload 已给出 jsonl 路径，找那条尚无 `tool_result` 的 `tool_use`
   block 取其 id。同样的消歧问题，外加一次文件读取。

先做一次交互态探针（卡片挂着时终端里是否同时存在原生对话框）再决定要不要走这两条路：
若原生对话框不与 hook 并行，Claude 侧根本不会有「终端作答」，(c) 对它就是多余的。

**探针结论（2026-10-21，measured）：原生对话框与我们的卡同时存在。** 触发一次 `Write`
权限请求后，`hook-ingress.log` 里该 `PermissionRequest` 仍处于 pending（无任何 `Retire`），
而终端已显示它自己的 `Do you want to create …?` 对话框。所以「终端作答」是真实场景，
Claude 侧缺 (c) 是**实际缺口**而不是理论缺口：用户在终端答完后，卡片只能滞留到 TTL。

同一次观测也说明 `awaitAutomatedChecksBeforeDialog` 在这条路径上是关闭的——hook 与对话框
并行跑，不是「hook 先给决定、不给才弹框」。注意 CodeBuddy 相反：它的 hook 先 await，
不给决定才弹自己的框（`checkPermission` → `dispatchReplPermissionRequest` → 否则
`requestSecurityApproval`）。

## 已知缺口（接受，不补）

- **用户在终端里点拒绝时没有信号。** 工具不执行 → 没有 `PostToolUse` → 卡片只能等 TTL。
  用「同会话 `Stop` 且此时无其他工具在跑」去近似会重新引入间接信号，不做。
- **按下 Esc 中断后卡片会滞留到 TTL（或到 agent 退出）。** 那条连接仍然活着，我们无从得知
  turn 已被放弃。要缩短只能靠更短的 TTL，而那会损害正常作答的耐心。
- **Claude Code 在终端里作答后卡片同样滞留到 TTL**（探针实测，见上）。这与上一条同源：
  终端答完不会让那条 hook 连接消失。

## 顺带修正

`GLOSSARY.md` 声明「hook 超时必须长于 TTL」，但 `HookInstaller` 写的是 `timeout: 300`，TTL 滑块
上限也是 300——拉到最大即相等，谁先到是竞态。改为 600。

## 被否掉的替代方案

- **保留启发式但收窄到 `Stop` / `UserPromptSubmit`**：仍然拿「有进展」当「已答复」，只是把
  误撤概率调低；子 agent 的 `Stop` 依旧会误伤。
- **按「同会话 + 同 tool_name」近似关联**：并行两个 Bash 时照样误撤，等于把 bug 降噪而不消除。
- **改 wire protocol，去掉 helper 的 `shutdown(SHUT_WR)`，用真实 EOF 判死**：两端版本必须严格
  同步，错配的失败模式是静默的；既然 `LOCAL_PEERPID` 已经不需要协议配合，不值得付这个代价。

## 修订 2026-12-04：终端里点「允许」不再滞留到 TTL

上文「已知缺口」的第一条——**Claude Code 在终端里作答后卡片滞留到 TTL**——已修。另外两条
（终端里点拒绝、Esc 中断）不变。

### 新增的证据类型

`PreToolUse` 与 `PermissionRequest` 描述的是**同一次工具调用**，前者带 `tool_use_id`，后者不带。
在 `PermissionRequest` 没有 id 时，若同 session、同 `tool_name`、规范化 `tool_input` 完全相同且
在 10 秒窗口内**唯一命中**一条 `PreToolUse` 记录，卡片继承该 id；随后 `PostToolUse` /
`PostToolUseFailure` 走既有的精确匹配撤卡。

这不算 ADR 上文否掉的「间接信号」：它匹配的是同一次调用的确切输入，不是「agent 有了新进展」
的启发式；且它只决定 UI 卡片何时消失，不产生 allow/deny，最坏情况是退回 TTL 行为。

### 实测依据（2026-12-04，Claude Code 2.1.332）

- `PermissionRequest` 的 zod schema 仍只有 `tool_name / tool_input / permission_suggestions /
  mcp_server`——没有 `tool_use_id`，上文的结论未过期。
- 本机 `hook-payloads.log`：11/24 以来 Claude 的 33 条权限请求，33 条都能在 10 秒内找到同
  session、同工具、同 `tool_input` 的 `PreToolUse`；候选数分布只有 0（早期未装 PreToolUse 的
  旧会话）和 1，从未出现 ≥2。
- 真会话实测：在 TUI 对话框里点 `Yes`，同一秒出现 `Retire reason=tool-completed age=0s`。

### 实现规则

- 继承条件：session + tool_name + `JSONSerialization(.sortedKeys)` 后的 `tool_input` 完全相等，
  且年龄 ≤ 10 秒；**仅唯一命中**才继承，多个候选视为无证据（退回 TTL）。
- 记录命中即消费；`PostToolUse` / `PostToolUseFailure` 到达时按 id 删除该记录；清扫器顺带清理过期项。
- 覆盖范围：Claude 的权限卡与 AskUserQuestion 卡（后者在用户答完的瞬间就有 `PostToolUse`，
  几乎即时消失）。

### 仍然存在的缺口

- 终端里点**拒绝**、按 **Esc**：没有任何事后事件。2.1.332 的 `PermissionDenied` hook 只在
  auto mode 分类器拒绝时触发（二进制调用点确认），用户手动拒绝不走它。仍然只能等 TTL。
- 卡片消失的时机是**那次工具执行完**（`PostToolUse`），不是点下允许的瞬间；长命令会相应延迟。
