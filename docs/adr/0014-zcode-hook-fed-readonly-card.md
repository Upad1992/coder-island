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
| `PermissionRequest` 的 payload 形状、`{}` 回复是否等于放行 | **未验证** | 首个真实 payload 会落到 `hook-payloads.log`（`permission-zc` 已挂 dump） |
| 配置文件 `~/.zcode/cli/config.json` 结构、`hooks.events.{}` | measured | 本机读取（2026-11-19） |

**未验证项里有一条红线**：如果 `PermissionRequest` hook 回 `{}`（exit 0、无输出）被 ZCode 解释为
「放行」而不是「无决定→走原生弹窗」，那就等于每装一个 hook 自动批准所有权限——不可接受。
验收时必须先在一个真实权限请求上确认 ZCode 仍然弹出它自己的对话框；若被解释为放行，
停用 `PermissionRequest` hook（回退为不接权限通知），并在此 ADR 补记。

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
  `{}` 的含义，表现为「ZCode 再也不通知」或更糟（见上面的红线段）。`permission-zc` 的
  payload 有 dump，ingress 日志有逐事件 trace，排查从这两处进。
- hook 是行唯一的存在证明：用户开着 ZCode 会话但 30 分钟无事件，行会消失（与 Trae 的
  30 分钟活动窗同一取舍）。GUI 会话空闲时不响完成通知也源于此——事件驱动模型里
  没有事件就没有通知。
- `PermissionRequest` 不带 matcher（全工具匹配）：ZCode 的工具集会增长，白名单会静默漏
  （CodeBuddy 的同类教训）。代价是权限请求可能比预期多，但只读卡+5s 即回，成本可控。
- 首个真实 payload 到手前，`session_id` / `cwd` 键名按 Claude 形状假设（snake_case，
  兼容 camelCase）。dump 会验证。
- **重新评估的触发条件**：ZCode 出现可验证的决策回传 schema（`updatedPermissions` /
  `permissionDecision`）→ 补原地审批；ZCode 提供会话级跳转手段（AX 树 / URL scheme）→
  补精确跳回；`{}` 被解释为放行 → 停用 `PermissionRequest` hook。
