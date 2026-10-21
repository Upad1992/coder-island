# Trae CN 只接「一轮结束」，不接「等用户」

Trae CN 是 GUI agent：没有终端 tty 可供定位，也不像 CLI 那样能在工具调用前接受外部决定。
`SRS.md` 阶段 5 原本假设它能像 CodeBuddy 那样挂 hook，实测推翻了这一假设。

## 调研结论（2026-10-21，全部为 measured）

**1. hooks 存在，但 IDE 的 Agent 模式不执行。**

二进制里协议是完整的（`libai_agent.dylib`：`PreToolUse` / `PostToolUse` / `PreCompact` /
`PostCompact` / `SessionStart` / `Notification`，`permissionDecision` / `blocking_error`，
与 Claude Code 字段同构），配置也可读（`<workspace>/.trae/hooks.json`、`~/.trae-cn/hooks.json`，
schema 需 `version: 1`）。四组配置全部试过——项目级 / 全局 × 缺 `version` / 补齐 `version`，
以及 matcher 从枚举 key `RunCommand` 改为真实值 `run_command`——均未触发。
`probe-c.txt` 证明动作确实执行了，只是 hook 一次都没被调用。

结论：这套 hooks 服务于 SOLO / 云端任务路径，IDE 里的 Agent 面板不走它。
另记一条将来可能有用的事实：`matcher` 匹配的是工具名的**值**（`run_command`、`create_file`、
`write_to_file`、`edit_file_search_replace`），不是枚举 key。

**2. 没有可供观察的系统通知。**

代码里有 Electron `Notification` 三态（`ai_task_waiting_tip` / `ai_task_completed_tip` /
`ai_task_abnormally_stopped_tip`，失焦才发，5 秒防抖），但 macOS 通知中心数据库里
**没有任何 Trae 记录**。用户能感知到的只有 Trae 自己播的音效。

**3. 权限审批在真实使用中几乎不发生。**

即使用户把审批档案设为 `manual_approval`（`~/.trae-cn/permission/global.json`），
`rm -rf` 这类命令仍被直接放行，没有弹出确认框。
因此 `SRS.md:580` 那条「关掉 Trae 审批后只保留弹卡+跳转」的验收场景，在现实中**没有对象**。

**4. 唯一可靠的信号：会话快照是一个明文 git 仓库。**

`~/Library/Application Support/Trae CN/ModularData/ai-agent/snapshot/<sessionId>/v2/.git/refs/tags/`
下的 tag 名直接描述生命周期：`chain-start-*` / `before-chat-turn-<turnId>` /
`toolcall-<turnId>-<callId>` / `after-chat-turn-<turnId>` / `user-<ts>.<pid>`。
12 个历史 session 的 `before` / `after` 数量严格一对一，配对标定可靠；
轮询只需 `ls refs/tags/` 比集合，1–2 秒间隔成本可忽略。

## 决定

Trae 的能力矩阵只有两项：**完成通知 + 跳回**，没有原地审批。
信号源是 snapshot git tag 轮询：某 `turnId` 存在 `before-chat-turn` 而尚无
`after-chat-turn` 时视为进行中，`after` 出现即视为这一轮结束。

## Considered Options

- **hook 注入（被否）**：唯一能拿到工具级精度、并能回传决策的路径，但 IDE Agent 模式不执行。
- **读通知中心（被否）**：Trae 根本不投递，且读取需要 Full Disk Access。
- **AX 轮询窗口（未采纳）**：可检测问题卡片出现，但 Electron 自绘内容能否被 AX 读出未验证，
  需要辅助功能权限，且文案一变就失效。
- **rules 强制 agent 调 MCP 工具（未采纳，留待将来）**：精度最高——问题能直接出现在刘海上、
  答案能回传；但 rules 是软约束，模型可能不遵守，且未做任何验证。
- **只轮询 snapshot（选定）**：零外部依赖、零权限、已在用户真实任务上验证配对稳定。

## 实现（2026-10-21 落地）

- `AgentManager.scanTraeSessions()` 复用现有自适应扫描 timer（活跃 1s / 空闲 3s），读
  `snapshot/*/v2/.git/refs/tags/`，用 `before`/`after` 配对判状态，`completionMarker = turnId`。
- 合并层给 Trae 开了一个例外：Trae 没有 hook，轮询是唯一真相，所以允许 `.justFinished → .running`，
  否则第二轮完成不会响。唯一保留的拦截是「用户已确认的 marker 不再复活」。
- 项目名链路：`sessionId` → `sessionLocalProjectId`（只能从
  `logs/<run>/window1/renderer.log` 的 `[Handoff] stage=entry_state_evaluated payload=` 行拿到）
  → `sandbox/<projectId>.json` 的 `dir_type == "workspace"`。任一级缺失就降级成 `Trae`，
  不影响通知本身。
- 生命周期窗口：`running` 只在最近 30 分钟有 tag 活动时显示（挡掉崩溃或休眠留下的僵尸会话）；
  已结束的会话停留 10 分钟后从列表移除。
- 跳回零代码：`terminalApp = "Trae CN"` 命中 `jumpToTerminal` 的通用 `app.activate` 分支。
- 图标暂借 `CodeBuddyPixelChar` 并用品牌紫染色区分，专用像素角色待单独设计
  （`AgentRowView` / `NotchView` 里都留了 `TODO(trae)`）。

一条实测补充：Trae 自己的「叮叮」两声是**审批提醒**音效，既不是完成提醒、也不进通知中心。
所以「刘海响了而 Trae 没响」是常态，正是这个工具的价值；反过来 Trae 响审批时我们不会响。

## Consequences

- 轮询只能回答「这一轮结束了吗」，回答不了「它是在跑还是在等你」。Trae 抛出
  AskUserQuestion 时 turn 已经闭合，所以等待期间看起来与「已完成」完全一样。
  卡片文案必须中性（例如「Trae 这一轮结束了」），不能写「已完成」——否则用户点进去
  才发现还要选一项。
- 无法在刘海原位回答 Trae 的问题；点击只能跳回（`SRS.md:43` 对 GUI 的底线）。
- 轮询路径依赖 Trae 内部实现，升级后可能静默失效（没有 tag 就永远不触发），
  必须写日志，否则表现为「Trae 再也不通知了」而查不出原因。
- 恢复用户原有 hook 配置时保留了 `matcher: "RunCommand"` 原样。它按上述证据本来就无效，
  但既然 IDE 模式不执行 hooks，改动它没有收益，按「最小改动」原则还原。
- **重新评估的触发条件**：Trae 设置页出现 Hooks 入口 / 官方文档发布 IDE 侧 hooks /
  snapshot 目录结构变化。三者任一出现，优先回到「hook 注入 + 原位审批」。
