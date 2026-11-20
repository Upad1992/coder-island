# ZCode: hook-fed read-only card, no in-place approval

ZCode Desktop 是 GUI agent（`dev.zcode.app`），但与 Trae / WorkBuddy 不同：**它的 hook 机制是活的**。
`PermissionRequest` / `Stop` 等七种事件真实触发（ZCode 客户端 hook 文档；本机 §7.1 第 11 条曾实测
`PreToolUse` 带 `tool_input` + `tool_use_id` 触发），所以接入走 hook 而不是轮询——这是第一个
事件驱动的 GUI 平台。

## 决定

- **能力集 `[.notify, .jump]`**（用户 2026-11-19 指定范围：权限请求时 / 结束会话时通知 + 跳转）。
  不做原地审批：`PermissionRequest` hook 立即回「无决定」，ZCode 弹它自己的对话框，决定权留在 ZCode。
  将 ZCode 的决策回传 schema 验证清楚之前，挂阻塞连接等于拿整个会话的等待去赌一个未验证的协议。
- **权限请求 → 只读通知卡**（`noticeCards` 路径，同 CodeBuddy 提问卡的形态）。卡片文案是
  工具调用的一行描述（`describeToolInput`），AskUserQuestion 的请求直接引用问题文本。
  撤卡信号（按因果证据原则，ADR 0006）：同会话的 `PostToolUse`（工具已放行执行）、
  `PostToolUseFailure`（被拒）、`Stop`（轮次已结束）三者之一，TTL 兜底。同会话工具调用串行，
  所以这三个信号不会误伤别的请求。
- **会话行由 hook 流供养**（CodeArts 式注册表，不是文件扫描）：每个 payload 双重身份——
  权限动作只挂卡，事件动作顺带当心跳。`Stop` 记 `finishedAt`，行停留 10 分钟后移除；
  活动窗 30 分钟（沿用 Trae/WorkBuddy 的窗口值）。
- **行 pid 恒为 0**。所有 ZCode 会话共用同一个 hook 父进程（app 的 helper），pid 不构成会话身份；
  非 0 会让 `resolveSessionIdentity` 的 pid 回退把并发会话并进同一行。与 Trae / WorkBuddy 同款。
- **跳回零代码**：`terminalApp = "ZCode"` 命中 `jumpToTerminal` 的通用 `app.activate` 分支。
  跳到具体会话不做——ZCode 没有 AppleScript/AX 层面已验证的会话定位手段，按用户要求放弃。

## 证据等级

| 事实 | 等级 | 来源 |
|---|---|---|
| 七种事件名 / matcher / enabled 默认关 / 60s 默认超时 / inline 执行 | documented | ZCode 客户端 hook 文档（zcode-guide diagnosing-hooks skill） |
| `PreToolUse` 真实触发、带 `tool_input`/`tool_use_id` | measured | 本机 2026-10-21（AGENTS.md §7.1 第 11 条） |
| `PermissionRequest` 的 payload 形状 | **measured** | 本机 2026-11-20：snake/camel 双份键（`session_id`+`sessionId`、`tool_name`+`toolName`、`tool_use_id`+`toolCallId`），带 `cwd`、`mode`、`transcript_path`，无 `permission_suggestions` |
| `{}` 回复 ≠ 放行 | **measured** | 本机 2026-11-20：AskUserQuestion 触发后 ZCode 仍弹自己的对话框（用户肉眼确认），工具 33s 后才执行 |
| 会话行 / 撤卡 / 跳回 / Stop→完成通知 | **measured** | 本机 2026-11-20：`Retire reason=tool-completed age=33s`；点卡跳回；`Stop` 在 turn 真正结束时触发 |
| 排队消息不算新 turn | **measured** | agent 未结束时提交的下一条消息：无 `UserPromptSubmit`、无 `Stop`；turn 真正结束后两者才出现 |
| 压缩会话以一次性 sid 广播 `SessionStart` | **measured** | 本机 2026-11-20：两条 SessionStart（不同 sid）两秒内到达、后续零事件，各产生一行幻影行 → 84c27a0 修复：SessionStart 不建行 |
| 配置文件 `~/.zcode/cli/config.json` 结构、`hooks.events.{}` | measured | 本机读取（2026-11-19） |

**红线（第 4 条）已实测闭环**：`{}` 被解释为「无决定」，ZCode 走自己的原生弹窗，不存在自动放行
表面。补充测得：本机 yolo 模式下普通 Bash（含 home 目录写入）**根本不产生 `PermissionRequest`**
——权限卡只出现在真正需要用户介入的时刻（如提问），这正是通知卡的适用场景；hook 无从放行
不存在的东西。

## 实现

- `HookInstaller.mergingZcodeHooks(into:)`：纯合并函数，两条 ParserTests 逻辑用例
  （保留用户条目 + 幂等）。写入 `~/.zcode/cli/config.json` 的 `hooks` 子树：
  `enabled` 强制 true（config-file hooks 默认禁用且无 plugin hook 可以自动开启——文档陷阱第 1 条），
  `events` 下注册 `PermissionRequest` + `SessionStart`/`UserPromptSubmit`/`PostToolUse`/
  `PostToolUseFailure`/`Stop`，每个 hook 带 5s `timeoutMs` 熔断（ZCode inline 执行 hook，
  卡死会楔住会话；默认 60s 太长）。不装 `PreToolUse`（每个工具调用前同步执行，PostToolUse +
  UserPromptSubmit 已够活）。uninstall 只删含 `coder-island` 的条目，`enabled` 留着不动
  （用户的配置 hooks 可能依赖它）。
- 两个新启动器 `coder-island-zc-permission` / `coder-island-zc-event`，动作行
  `permission-zc` / `event-zc` 区分平台——wire 上只有动作行声明「谁在说话」，沿用
  `permission-cb` / `event-cb` 的既有模式。helper 二进制无改动。
- `AgentManager.registerZcodeSession`：注册表 + 直接插行（首个事件当轮生效，
  Stop 也能放音）；`scanZcodeSessions` 只决定行的存活窗口，状态一律 `.idle` 占位，
  由 hook 流写状态（合并层把 `.zcode` 加进 CodeBuddy/CodeArts 的「hook 是唯一状态源」豁免）。
- 视图：`AgentGlyph.zcode` 是金色（0.95, 0.78, 0.28）大写 Z，两格笔画、无眨眼（同 D / 8 的规则）。
- 卡片提示文案改为「Answer in <platform>」而非「in the terminal」——readOnly 卡不再假定终端。

## Consequences

- 整条链路依赖 ZCode hook 文档描述的事件语义。一个升级如果改名事件、改 payload 键或改
  `{}` 的含义，表现为「ZCode 再也不通知」或更糟。`permission-zc` 的 payload 有 dump，
  ingress 日志有逐事件 trace，排查从这两处进。payload 形状已实测（见证据表），
  键名双份冗余，camelCase/snake_case 解析都有余量。
- hook 是行唯一的存在证明：用户开着 ZCode 会话但 30 分钟无事件，行会消失（与 Trae 的
  30 分钟活动窗同一取舍）。GUI 会话空闲时不响完成通知也源于此——事件驱动模型里
  没有事件就没有通知。实测补充：**排队消息不结束 turn**——agent 未结束时用户提交的
  下一条消息不产生 `UserPromptSubmit`/`Stop`，turn 真正结束才有完成通知。
- `PermissionRequest` 不带 matcher（全工具匹配）：ZCode 的工具集会增长，白名单会静默漏
  （CodeBuddy 的同类教训）。代价是权限请求可能比预期多，但只读卡+5s 即回，成本可控。
  yolo 模式下普通工具调用不产生 `PermissionRequest`，卡片量天然收敛。
- **`SessionStart` 不建行**（84c27a0）：压缩会话的一次性 sid 广播只会留下幻影行。
  真实会话的第一条实质事件（UserPromptSubmit / PostToolUse / PermissionRequest /
  Stop）才建行——恰好也是行开始有意义的时刻。若将来发现某类真实会话只有
  `SessionStart`（例如用户打开会话后一句话不说），行会延迟到它第一次活动为止，
  属可接受降级。
- 「跳到对应会话」未做，ZCode 无已验证的定位手段；用户已同意放弃。
- **重新评估的触发条件**：ZCode 出现可验证的决策回传 schema（`updatedPermissions` /
  `permissionDecision`）→ 补原地审批；ZCode 提供会话级跳转手段（AX 树 / URL scheme）→
  补精确跳回；`{}` 被解释为放行 → 停用 `PermissionRequest` hook（实测已排除）。
