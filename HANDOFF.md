# 交接说明（截至 2026-10-22 夜，P3 收官；下一个任务 = 阶段 8 WorkBuddy）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 20 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`；HEAD 见 `git log -1`（本文件自己也是提交）
- 本轮共 20 个提交，从 `00607a2`（SIGPIPE 兜底）起算
- 回归 **56/56**（2026-10-22 21:21 针对本轮 Swift 改动重跑）；`BUILD SUCCEEDED`
- 远端：`origin/feat/multi-agent-notch` 已被**用户自己**推到 `8bdd1b2`；本地领先 2 个提交
  （`55c1459` 之后的文档提交）。**未打 tag、未合入 `stable`**
- 已安装 app = 当前 HEAD 的 Debug 构建（pid 会变，用 `pgrep -x "Coder Island"` 查）；
  `~/.codeartsdoer/plugins/coder-island.ts` 与 bundle 内那份 hash 一致（`6fbb27bb…`）
- 工作区只剩两样：`.claude/settings.local.json`（工具自动写，别提交）、
  `scripts/probe-codearts.sh`（刻意未跟踪，内含会卡死 CodeArts 的裸 await）

## 2. 这一轮解决了什么

P3 CodeArts 四层（SIGPIPE 兜底 / 上报重试 / 阻塞式就地批准 / 设置页安装）全部落地并通过验收，
证据在 `docs/codearts-investigation.md §9–§10`；决策见 `docs/adr/0008`、`0009`、`0010`。
本轮另外修了三个实测出来的缺陷：

- **设置页状态不刷新**（`993a971`）：窗口被复用，`.onAppear` 只跑一次 → 改听
  `NSWindow.didBecomeKeyNotification`；
- **控制菜单遮挡**（`1f645d9`）：0.92 透明让行文字透出 + 菜单高度不计入展开高度被裁 →
  不透明底板 + 压缩行高（窗口层是红线，不能改）；
- **卡片标题误显示 Claude**（`55c1459`）：`agentDisplayName` 的二元三目 → 按 origin 显式 switch。

行为上确认了两条（已写进 `docs/known-gaps.md`）：CodeArts 默认无 permission 规则时读操作也要问；
回合结束后写 `~/.codeartsdoer/memory/` 同样出卡——**用户明确要保留这些卡**，用来感知记忆机制。

**SRS §13 阶段 6（视觉）押后**：`docs/design-spec.md §10/§11` 记着 2026-10-21 的裁定——
等用户用一段时间、指出具体交互问题之后再动。6.2 的三批落点与验收已备查，别主动开工。

## 3. 接下来的两项任务（严格按顺序）

| 阶段 | 平台 | SRS 位置 |
|---|---|---|
| **8（先做）** | WorkBuddy | `SRS.md §13 阶段 8` |
| 9（后做） | DuMate | `SRS.md §13 阶段 9` |

**形态已定（2026-10-22 与用户确认）**：卡片**只读**，没有允许 / 拒绝，唯一动作是点击把对应
GUI 激活到前台。每个阶段都先做「只读调研 → 拿到信号结论 → 用户确认 → 再接线」，
不要跳过 8.1 / 9.1 直接写代码。

**两个还没定的假设**（调研出结论后再定）：

1. 跳回粒度 = 激活 app 即可（这两个 GUI 没有 tab 概念）；
2. 拿不到「等待授权」级别的信号时，退回 Trae 式「这一轮结束了」卡，**文案不得冒充授权**。

**只读卡的样式要避开 SRS §13 的 6.5 记录**：只读卡如果渲染得像可提交（带选项行），用户会
以为点了能作答，结果没反应。做法是整张卡只有一个动作，文案明写「跳回 WorkBuddy」。

## 4. 已核事实与参考落点

| 项 | 值 | 证据 |
|---|---|---|
| WorkBuddy | `com.tencent.workbuddy.mac`，5.9.0，Electron（`Contents/Resources/app.asar`） | 实测 |
| WorkBuddy 目录 | `~/Library/Logs/WorkBuddy/`、`~/Library/Application Support/com.tencent.workbuddy.mac/` | 实测 |
| DuMate | `com.baidu.qianfan.desktop`，1.0.86，Electron | 实测 |
| DuMate 目录 | `~/Library/Application Support/qianfan-desktop-app/` | 实测 |

Trae 是同类里唯一的先例（ADR 0004：只有「一轮结束」，没有权限级信号）：
`AgentStatus.swift:9/19/59`（AgentType / displayName / capabilities `[.notify, .jump]`）、
`AgentManager.swift:1353`（`scanTraeSessions`）、`:2454`（`TraeSnapshotReader`）。

`docs/codearts-investigation.md` 是唯一的 CodeArts 考古入口（§0 是旧结论、§9 是实现后实测、
§10 是验收）。**`permission.ask` 的 input 没有 `tool` 字段**，工具名只能取 `permission`。

## 5. 日志速查

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/lifecycle.log` | 进程与行生命周期：`launch` / `sweep-*`（每 10 秒）/ `conn-accept|handled` / `row-add` / `row-remove reason=…` |
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 action 一行；`SessionReport` / `PermissionRequest` / `Answer` / `Retire` |
| `~/Library/Logs/CoderIsland/status-trace.log` | `session_appeared` / `status_changed`，按 `agent=…` 过滤 |
| `/tmp/coder-island-codearts.log` | CodeArts 插件诊断。**临时日志，稳定后要删掉这段** |
| `~/Library/Logs/WorkBuddy/` | WorkBuddy 自己的日志，阶段 8.1 的调研入口 |
| `~/Library/Application Support/qianfan-desktop-app/` | DuMate 的状态目录，阶段 9.1 的调研入口 |

时间戳是 **UTC**。app 在跑时**不要**跑 `--run-parser-tests`（AGENTS §7.1 第 1 条）；
`--run-parser-tests` 启动的实例可能不会自己退（第 23 条），跑完要核对命令行再停。

## 6. 新会话提示词（可直接粘贴）

```
新会话任务：SRS §13 阶段 8 —— WorkBuddy 只读卡 + 跳回。只做这一个阶段，别顺手做 9。

先读 HANDOFF.md 全文，再读 SRS §13 的「阶段 8」与 docs/adr/0004（Trae 的取舍）。
AGENTS.md 会自动注入，不用读。

第一步只做 8.1：只读调研 WorkBuddy 有没有「等待授权」的可读信号。入口：
  - /Applications/WorkBuddy.app/Contents/Resources/app.asar（Electron，可解）
  - ~/Library/Logs/WorkBuddy/
  - ~/Library/Application Support/com.tencent.workbuddy.mac/
产出 docs/workbuddy-dumate-investigation.md，每条结论标注 measured / documented / 无信号，
并明确回答：能不能做到「授权级」提醒，还是只能到「一轮结束」。

拿到结论后先停，把结论和卡片文案方案讲给我，等我确认再写产品代码。

形态已定：卡片只读，没有允许/拒绝，唯一动作是点击把 WorkBuddy 激活到前台。
只读卡要避开 SRS §13 的 6.5 记录那个坑（渲染得像可提交、点了没反应）：
整张卡一个动作，文案明写「跳回 WorkBuddy」。

红线：
  - 不改 WorkBuddy / DuMate 自己的任何配置或文件；调研只读，不往 GUI 里注入代码
  - 不要 kill 任何进程，除非 ps -o pid,ppid,lstart 核对过归属（§7.1 第 18 条）
  - 不新建 .swift 文件；不动 NotchWindow.swift；不引第三方依赖；不引入 XCTest
  - app 正在跑时不要跑 --run-parser-tests
  - xcodebuild 重定向到文件再 grep BUILD SUCCEEDED；debugLog 走 os_log 不落文件
  - 合成点击与 AX 都碰不到刘海面板，交互验收只能靠人
  - 可以自己提交，但绝不 push、不打 tag、不 merge
  - 一步一确认：先复述任务与假设，列出要改的文件，等我明确确认再动手
```
