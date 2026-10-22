# 交接说明（截至 2026-10-22 夜，P3 CodeArts 四层验收完成）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 20 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`；HEAD 见 `git log -1`（本文件自己也是提交）
- 本轮共 19 个提交，从 `00607a2`（SIGPIPE 兜底）起算
- 回归 **56/56**（2026-10-22 21:21 针对本轮 Swift 改动重跑，`ParserTests: 56/56 passed, 0 failed`）；`BUILD SUCCEEDED`
- **未 push、未打 tag、未合入 `stable`**
- 已安装 app = 当前 HEAD 的 Debug 构建（20:54 启动，运行时 pid 会变，用 `pgrep -x "Coder Island"` 查）；
  `~/.codeartsdoer/plugins/coder-island.ts` 与 bundle 内那份 hash 一致（`6fbb27bb…`）
- 工作区只剩两样：`.claude/settings.local.json`（工具自动写，别提交）、
  `scripts/probe-codearts.sh`（刻意未跟踪，内含会卡死 CodeArts 的裸 await）

## 2. 这一轮解决了什么

**上一轮（A–D）**：SIGPIPE 兜底、插件上报重试、阻塞式就地批准、设置页安装/卸载。
决策见 `docs/adr/0009`、`docs/adr/0010`，实测细节见 `docs/codearts-investigation.md §9`。

**本轮把「已实现但未验」的四件全部验完**，完整证据在 `docs/codearts-investigation.md §10`：

1. **100 秒超时退回 TUI —— 通过。** 真实 `edit` 请求全程不点卡：`timeout after 100000ms`
   → `permission.ask -> ask in 102213ms` → TUI 自弹 → `Retire … peer-gone age=107s`，
   超时之后零重试。102 秒的差额来自握手失败那 2 秒，符合预期。
2. **设置页 `outdated` —— 通过，但先修了一个缺陷。** 首次验证失败：hash 与 bundle 不同时，
   重开设置页仍显示 `installed`。原因是设置窗口被强引用复用，行上的 `.onAppear` 只在首次挂载
   触发。改成监听 `NSWindow.didBecomeKeyNotification` 后重开即显示 `outdated`，点 Install
   后 hash 复原（`993a971`）。
3. **跳回 iTerm2 —— 通过。** 同一窗口双标签、焦点先停在第 1 页，点刘海里那一行切到第 2 页的 TUI。
4. **控制菜单遮挡 —— 已修（`1f645d9`）。** 实际是两个问题：底板 `0.92` 透明让行文字透出来
   （看起来像重叠），以及菜单高度不计入展开高度导致底部被 `clipped()` 切掉。窗口层是红线
   不能改，于是改为完全不透明底板 + 压缩行高（34→27pt、字号 13→12），菜单整体塞进最矮面板。
5. **卡片标题误显示 Claude —— 已修（`55c1459`）。** `agentDisplayName` 原本是二元三目，
   `origin` 不是 codebuddy 就落到 Claude；改成按 `origin` 显式 switch，CodeArts 返回 CodeArts。

**顺带确认的行为**：一轮任务连出 10 张卡是正常的——`codearts_cli.json` 没有 permission 规则，
`read` / `glob` 也要问；回合结束后 CodeArts 往 `~/.codeartsdoer/memory/` 写记忆同样要权限。
两条都写进 `docs/known-gaps.md`。

## 3. 下一步（按优先级）

1. **SRS §13 阶段 6（视觉调整）是唯一剩下的开发任务。** 6.1 提取设计参数产出
   `design-spec.md`，6.2 按参数调整卡片样式；6.3–6.5 在 SRS 里仍是「待定」，别自己拍板。
2. **收口**：合入 `stable` + 打 tag 是用户的动作，agent 不做。
3. **提问卡仍只读**：CodeArts 没有可用的作答 API（与 CodeBuddy 同）。

### 已否掉、别再提

- **把 `PERMISSION_WAIT_MS` 接到 TTL**：TTL 到点时服务端 `retire()` 会回写 `{}`，插件读到
  就立刻返回 `ask`，实际等待已经是 `min(TTL, 100s)`。接上去唯一的效果是把最坏等待从
  100 秒拖到 300 秒。代码位置 `HookServer.swift:505`、`coder-island.ts:306`。
- **让 agent 去改 `codearts_cli.json` 降卡量**：那是用户自己的环境（AGENTS §9）。可行片段
  与实测边界写在 `docs/codearts-investigation.md §11`，应用与否由用户决定。
- **对 `~/.codeartsdoer/memory/**` 的写卡做特殊处理**：用户明确要保留这些卡，用它们感知
  CodeArts 什么时候写记忆、记忆机制是否合理。别当噪音过滤掉。

## 4. 别重复挖

`docs/codearts-investigation.md` 是唯一考古入口。§0 是被推翻的旧结论，§9 是实现后实测，
§10 是四层验收记录。**`permission.ask` 的 input 没有 `tool` 字段**，工具名只能取 `permission`。

## 5. 日志速查

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/lifecycle.log` | 进程与行生命周期：`launch` / `sweep-begin|end`（每 10 秒）/ `conn-accept|handled` / `row-add` / `row-remove reason=…` / `send-failed` / `SIGPIPE caught`（带调用栈） |
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 action 一行；`SessionReport` / `PermissionRequest` / `Answer` / `Retire` |
| `~/Library/Logs/CoderIsland/status-trace.log` | `session_appeared` / `status_changed`，按 `agent=codearts` 过滤 |
| `/tmp/coder-island-codearts.log` | 插件自己的诊断（beat、send 结果、`permission.ask` 的 input、超时与重试）。**临时日志，稳定后要删掉这段** |

时间戳是 **UTC**。两个坑：`status-trace.log` 里搜 `codearts` 有大量假阳性（本会话副标题含这个词），
要按 `agent=codearts` 搜；app 在跑时**不要**跑 `--run-parser-tests`（AGENTS §7.1 第 1 条）。

## 6. 新会话提示词（可直接粘贴）

```
新会话任务：P3 CodeArts 的主体与验收都已完成，从 HANDOFF.md §3 的下一步接着做。

先读 HANDOFF.md 全文，再看 docs/known-gaps.md 的 CodeArts 一节。
AGENTS.md 会自动注入，不用读。

当前状态：四层（SIGPIPE / 上报重试 / 就地批准 / 设置页安装）全部落地并验完，
回归 56/56，15 个提交未 push、未打 tag。

红线（本轮踩过的，别再踩）：
  - 插件里任何 await 都必须有超时（AGENTS §7.1 第 20 条）；超时之后不得重试
  - 服务端只有 permission-ca 允许「JSON 完整即分发」，别把这个例外扩大到其他动作
  - 不要 kill 任何进程，除非 ps -o pid,ppid,lstart 核对过归属（§7.1 第 18 条）
  - 不新建 .swift 文件；不动 NotchWindow.swift；不引第三方依赖；不引入 XCTest
  - app 正在跑时不要跑 --run-parser-tests
  - xcodebuild 重定向到文件再 grep BUILD SUCCEEDED；debugLog 走 os_log 不落文件
  - 改用户级配置前备份到 /tmp/codebuddy-backups/<时间戳>/；覆盖插件前先 cp 备份
  - 合成点击不可用，刘海面板对 AX 与程序化输入都不可见，交互验收只能靠人
  - 可以自己提交，但绝不 push、不打 tag、不 merge
  - 一步一确认：先复述任务与假设，列出要改的文件，等我明确确认再动手
```
