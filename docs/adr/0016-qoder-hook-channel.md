# Qoder CN 走 hook 通道，不走轮询

需求（2026-11-20）：Qoder CN 作为 GUI agent 接入，只要求「有权限请求时或一轮结束时」通知 + 跳回；
能跳到具体会话更好，做不到就算了。参照对象是 Trae（ADR 0004），但结论不是 Trae 的轮询模型。

## 调研结论（2026-11-20，Qoder CN 0.5.14）

证据分级标注在每条后面（documented / measured / inferred）。

**1. Qoder 的 GUI 与 CLI 共用同一 agent runtime。**
Electron 壳（`app.asar`）内嵌 `@qoder-ai/qoder-cn-agent-sdk`（34 MB 混淆 worker runtime），
GUI 的日志目录里有 `qodercli/qoder-agent-sdk.log`，记录 `DaemonSession` 的开合
（`open_session` / `close_session`，sessionId 为 UUID）。
CLI 侧则是 `~/.qoder-cn/` 整套 Claude Code 形态的目录（projects / logs / settings.json / agents / skills）。
GUI 的 chat 会话由 host 进程驱动同一 worker 跑（measured：GUI 日志目录里的 daemon 会话记录 + `logs/qoder-context-hook.log` 里 `runId: host-*` 的 hook 调用）。

**2. hook 系统是 Claude 协议同构的，且对 GUI 会话同样活跃。**
内置技能文档 `builtin/hook-config/SKILL.md`（随包发布）列出了完整事件表：
`PreToolUse` / `PostToolUse` / `PostToolUseFailure` / **`PermissionRequest`**（“Tool requests user permission”）
/ `SessionStart` / `SessionEnd` / `Stop` / `StopFailure` / `SubagentStart` / `SubagentStop`
/ `UserPromptSubmit` / `Notification` / `PreCompact` / `PostCompact` / `TaskCreated` / `TaskCompleted`。
stdin 字段与 Claude 完全一致（`session_id` / `cwd` / `hook_event_name` / `tool_name` / `tool_input`），
stdout 同样走 `hookSpecificOutput.decision`（Zod schema 里 `behavior: allow/deny + updatedInput`）。
worker runtime 里有 `firePermissionRequestEvent` 的真实调用点，decision 会流回工具调用路径（documented + type declarations + call sites）。
`logs/qoder-context-hook.log` 显示内置 hook（`qoder-context-hook` 组件）在 host 会话里逐个触发
（measured：`post-tool-use` / `session-start` / `user-prompt-submit`，`runId: host-24201`）。

**3. 用户 hooks 的配置位置：`~/.qoder-cn/settings.json`。**
runtime 里 `RRA = {user: ".qoder-cn", project: ".qoder"}`，`getGlobalSettingsPath()` 拼到全局配置目录；
settings schema 里每个事件对应一个 `HookDefinitionArray`（`mergeStrategy: "concat"`）。
SKILL.md 写明三个作用域（project / local / user）与 `matcher` 语义：可选的工具名正则（documented）。

**4. 轮询没有对象——这是与 Trae 的本质差别。**
Trae 至少有 snapshot git tag 可配对；Qoder 的 GUI 会话**什么都不落盘**：
`~/.qoder-cn/projects/<dir>/<sessionId>.jsonl` 只有 CLI 跑出来的记录，GUI 会话（如 2026-11-19 的
`d33c701d-…`）没有对应 jsonl；`logs/sessions/<dir>/<sessionId>/segments/*.jsonl` 只有内部 phase
（`mcp_context.refresh` 之类），不含轮次与权限状态；`chat-session-turn-payload-buffer.sqlite`
两张表现在恒空（measured）。
所以 Trae 的「只轮询 snapshot」选项在这里**不存在**，hook 是唯一通道。

**5. GUI 会话是否会执行 settings.json 里的用户 hooks：inferred yes，待实测。**「内置 hook 在 host 会话触发」（结论 2，measured）+「hooks 与其他设置同源加载」（结论 3）
推出用户 hooks 同样会触发。但 Trae 的教训（ADR 0004 §1：hooks 存在而 IDE Agent 模式不执行）
说明这最后一步必须实测：装上 hook 后跑一次真实 GUI 会话，看
`~/Library/Logs/CoderIsland/hook-ingress.log` 是否出现 `event-qoder` 行。
**在实测通过之前，本 ADR 的结论 5 是推断，不是测量。**

**6. 跳回只能到 app 级。**
`CFBundleName = "Qoder CN"`，`terminalApp = "Qoder CN"` 命中 `jumpToTerminal` 的通用
`app.activate` 分支（与 Trae 同款，零额外代码）。存在 `qoder-cn://` URL scheme，
但没有找到能定位具体会话的深链证据——app 级激活就是当前实现，「跳到具体会话」按需求原话搁置。

## 修正（2026-11-20 实测后，先读这段再引用结论 4）

结论 4 的证据是错的：11-19 采样的 `d33c701d-…` 是一个**没跑过对话的预热会话**（`open_session`
后秒级 `close_session`，cwd 是家目录），用它判定「GUI 会话不落盘」是以空样本下结论。
实测：GUI 真实对话**会**写完整转录——`~/.qoder-cn/projects/<worktree>/<sessionId>.jsonl`
（95 KB，两轮人机对话，`entrypoint:"cli"`、`permissionMode:"auto"`）。
所以「轮询没有对象」不成立，Trae 式轮询在 Qoder 上是可行备选。**决定不变，理由修正**：
hook 仍是正选，因为它拿得到轮询拿不到的东西（`PermissionRequest` 与逐工具生命周期——
权限批准之前的动作不在转录里）、延迟也更低；轮询降级为「hooks 失效时的备选」，不是「唯一路径」。

## 实测（2026-11-20 08:47–08:48，全部为 measured）

用户在 Qoder GUI 里打开本项目跑真实任务（读 ADR + 两条 shell 命令），ingress 日志两轮完整周期：

    UserPromptSubmit sid=a9bf6fbb → PreToolUse/PostToolUse (Read/Bash) → Stop

- 行出现、运行中状态、完成音全部正常（用户肉眼确认）
- **权限请求未触发**：会话 `permissionMode:"auto"`，Qoder 静默放行，`PermissionRequest` hook
  没有被调用——权限卡路径已安装但未实测，记入 known-gaps；实测需把审批模式切到手动
- 跳转未单独点验：走与 Trae 相同的通用 `app.activate` 分支（代码路径已被 Trae 验证）
- 结论 5 升级为 measured：GUI 会话执行用户 settings.json hooks，确认

## 决定

- **通道**：hook。`PermissionRequest` → 权限卡（`permission-qoder` action）；
  `UserPromptSubmit` / `PreToolUse` / `PostToolUse` / `Stop` / `StopFailure` → 事件中继（`event-qoder` action）。
  `Notification` 不装：Qoder 自己的完成/空闲提示与 `Stop` 重复，且 Claude 那条「通知里带 transcript_path
  的提问兜底」在 Qoder 没有对应物。
- **会话模型**：hook 事件注册表（`AgentManager.qoderSessions`），CodeArts 心跳注册表的加厚版——
  事件不但宣告存在，还带状态（running / justFinished / error）。GUI 会话没有进程可查（一个 app 进程
  服务多个 chat）、没有转录可读，注册表就是唯一真相；合并层把 Qoder 并入
  trae/workBuddy/duMate 的双向豁免分支（允许 `.justFinished → .running`，只拦已确认 marker 的复活）。
- **能力上限**：notify + jump。协议上 `PermissionRequest` 能回 decision，原地审批理论可行，
  但未经 GUI 实测之前不开放（红灯：没有测过的回写路径不进能力矩阵）。实测通过后再开 `.approve`。
- **安装**：并入现有 `askHooksEnabled` 开关（与 CodeBuddy 同待遇），合并写
  `~/.qoder-cn/settings.json`，保留用户已有 hooks，重复安装幂等；卸载只删 `coder-island` 条目。
- **跳转**：`terminalApp = "Qoder CN"` 走通用 `app.activate`。

## Considered Options

- **只轮询 transcripts（被否）**：GUI 会话不写 projects jsonl，没有可轮询对象（结论 4，measured）。
- **轮询 session segments 日志（被否）**：只有内部 phase，没有轮次/权限事件（measured）。
- **读 Electron 侧 SQLite（被否）**：turn buffer 恒空且 schema 未稳定，GUI 状态没有可依赖的持久投影。
- **PermissionRequest 直接开 approve（暂缓）**：协议支持，但 GUI 回写路径未实测；先 notify+jump，
  实测后升能力，符合「能力上限 = 已验证的事实的并集」。

## 实现（2026-11-20 落地，commit e895adc）

- `AgentType.qoder`（displayName "Qoder"，capabilities `[.notify, .jump]`）。
- `PermissionOrigin.qoder`；`permission-qoder` 复用 permission 分支（拒绝文案走 Claude 形状——
  Qoder 追加 reason，不像 CodeBuddy 整体替换）；`event-qoder` 复用 event 分支但走独立回调。
- `AgentManager.applyQoderHookEvent`：事件进注册表；`Stop` 在事件路径直接播完成音
  （registry marker 用 `hook-stop:` 前缀，合并层视作「音已放过」不再重复）；
  `scanQoderSessions()` 出行：running 30 min 活跃窗、finished/error/idle 10 min，
  注册表条目超过 30 min 无活动即清。
- `HookInstaller.mergingQoderHooks`（纯函数，3 个回归测试）：`PermissionRequest` 一条无 matcher
  兜底（Qoder 的 matcher 是可选工具名正则，省略即全量；工具白名单会静默漏新工具——CodeBuddy 同款理由），
  事件键挂 `event-qoder`，`PreToolUse` / `PostToolUse` 带 `matcher: "*"`，其余省略。
- 跳转零代码：`terminalApp = "Qoder CN"` 命中通用 `app.activate` 分支。
- 图标：7×7 大写 Q（环形 + 右下尾巴），靛蓝 `(0.36, 0.42, 0.92)`，无眨眼（与 duMate/codeArts 同类）。

## Consequences

- **GUI hooks 未实测前，Qoder 可能「永远不响」**。排查顺序：先看
  `~/.qoder-cn/settings.json` 里有没有我们的条目（安装层），再看
  `~/Library/Logs/CoderIsland/hook-ingress.log` 有没有 `event-qoder` 行（通道层）。
  按惯例：下结论「hook 没触发」之前必须先确认 hook 已安装（AGENTS.md §7.1 第 11 条）
  且 ingress 日志还在增长（第 1 条）。
- **权限卡与 Qoder 自己的弹窗并存**。approve 关闭时我们的卡只是通知 + 跳转入口；
  `×` 撤卡后 Qoder 在 chat 里出它自己的提示（PermissionView 的 dismissHelp 已按此写）。
  权限 hook 会阻塞 Qoder 的工具调用直到 TTL——notify 关闭时 HookServer 立即回 `{}`，
  Qoder 退回自己的审批 UI，不挂死。
- **app 重启后 Qoder 会话行清零**：注册表在内存里，重启即失；下一个事件重建。
  与 CodeArts 心跳模型一致，不算缺陷。
- **Qoder 升级可能改动 settings schema / 事件表**：重新评估的触发条件是
  `hook-config` SKILL.md 的事件表变化、settings schema 变化、或 GUI 会话不再触发用户 hooks。
  三者任一出现，回到本 ADR 重估。
