# 交接说明（截至 2026-10-23 上午，阶段 8 收官；下一个任务 = 阶段 9 DuMate）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 22 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`；`HEAD` 见 `git log -1`（本文件自己也是提交）
- `stable` 已快进合入并打 tag **`v0.7-workbuddy`**（该标签同时包含此前一直没合入的 P3 CodeArts 四层）；
  **未 push**，远端仍是 `origin/feat/multi-agent-notch` 的旧位置
- 回归 **57/57**（2026-10-23 10:01，含新增的 WorkBuddy 能力断言）；`BUILD SUCCEEDED`
- 已安装 app = 当前 HEAD 的 Debug 构建（`ditto` 原地覆盖，二进制 10-23 09:59:35）；
  运行中的实例用 `pgrep -x "Coder Island"` 查
- 学习到的顺序：**先 `ditto` 装 → 退 app → 跑 `--run-parser-tests` → 停测试实例 → 删 socket → `open -a`**。
  `--run-parser-tests` 起来的那只**不会自己退**，会变成常驻监听（§7.1 第 23 条），必须核对
  `ps -o pid,ppid,lstart` 后手动停
- 工作区残留：`.claude/settings.local.json`（工具自动写，别提交）、
  `scripts/probe-codearts.sh`（刻意未跟踪）

## 2. 这一轮解决了什么

阶段 8（WorkBuddy 只读卡）**全部落地并通过真机验收**，证据链完整：

| 环节 | 证据 |
|---|---|
| 调研 | `docs/workbuddy-dumate-investigation.md`（§4 是本轮四轮 hook 实验，含两次作废） |
| 决策 | `docs/adr/0011-workbuddy-polled-readonly-card.md` |
| 状态跳变 | `~/Library/Logs/CoderIsland/status-trace.log`：`running → waiting ×3 → justFinished`（2026-10-23T02:11:39–02:11:53Z），另有 `completion_sound` |
| 行生命周期 | `lifecycle.log`：`row-add agent=workbuddy id=workbuddy-7f4356b7-…` |

关键事实（细节在调研文档，别重复挖）：

1. WorkBuddy 的真实数据目录是 **`~/.workbuddy/`**，不是 `~/Library/Logs/WorkBuddy/`，也不是
   `~/Library/Application Support/com.tencent.workbuddy.mac/`（后者几乎是空的）。
2. 它内嵌 **CodeBuddy CLI**，以 `--serve --permission-mode bypassPermissions` 运行，配置目录被
   `CODEBUDDY_CONFIG_DIR` 重定向到 `~/.workbuddy`。
3. **提问对 hook 完全不可见**：`PreToolUse[matcher=AskUserQuestion]` 与 `PermissionRequest` 都实测
   不触发（仪器可信已核：CLI 进程晚于配置写入、同会话 jsonl 确有该工具调用）。
   不要再往这两条路上试。
4. 可用的两条路：`~/.workbuddy/workbuddy.db` 的 `sessions.status`（三态）+
   `~/.workbuddy/projects/*/<sessionId>.jsonl` 的 `function_call.arguments`（问题原文与选项）。
5. `AskUserQuestion` 是**工具名**，不是 hook 事件名 —— 第一轮就是把它当事件键写，静默无效。

**SRS §13 阶段 6（视觉）继续押后**：等用户用一段时间、指出具体交互问题之后再动。

## 3. 接下来的任务

| 阶段 | 平台 | SRS 位置 |
|---|---|---|
| **9（下一项）** | DuMate | `SRS.md §13 阶段 9` |

**形态已定**：只读卡，唯一动作是点击把 DuMate 激活到前台。先做 9.1 只读调研，
结论**追加到 `docs/workbuddy-dumate-investigation.md` §8**，不要新开文件。

9.1 的入口（HANDOFF 原值，尚未验证）：
`/Applications/DuMate.app`（Electron）、`~/Library/Application Support/qianfan-desktop-app/`。
**按 WorkBuddy 的教训，先找它真正的用户数据目录**（`--user-data-dir`、`*_CONFIG_DIR` 之类），
别直接相信这两个路径。

判据：能不能拿到「在等你」级别的信号；拿不到就退回 Trae 式「这一轮结束了」，文案不得冒充授权。

## 4. 已核事实与参考落点

| 项 | 值 | 证据 |
|---|---|---|
| WorkBuddy | `com.tencent.workbuddy.mac`，5.9.0，Electron 37.10.3，内嵌 codebuddy CLI 2.165.0 | 实测 |
| WorkBuddy 数据 | `~/.workbuddy/`（`workbuddy.db` / `projects/` / `logs/`） | 实测 |
| DuMate | `com.baidu.qianfan.desktop`，1.0.86，Electron | 实测（2026-10-22） |
| WorkBuddy 标识 | 借 `CodeBuddyPixelChar` + 青绿 `(0.10,0.72,0.65)`；改法见 `docs/adr/0011` 的落点表 | 实测 |

Trae 是同形态先例：`AgentStatus.swift:9/19/65`（AgentType / displayName / capabilities）、
`AgentManager.swift` 的 `scanTraeSessions()` 与 `TraeSnapshotReader`。
WorkBuddy 的扫描函数是 `scanWorkBuddySessions()`（同一文件，紧挨在 `scanTraeSessions` 之前）。

## 5. 日志速查

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/lifecycle.log` | `launch` / `sweep-*` / `conn-*` / `row-add` / `row-remove reason=…` |
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 action 一行 |
| `~/Library/Logs/CoderIsland/status-trace.log` | `session_appeared` / `status_changed`，按 `agent=…` 过滤 |
| `~/Library/Logs/CoderIsland/parser-tests.log` | 回归结果，最后一行是 `Parser tests: N/N passed` |
| `~/.workbuddy/logs/<date>/` | WorkBuddy 自己的日志；`sdk/conversations/<id>.log` 是逐会话状态机轨迹 |

时间戳是 **UTC**。app 在跑时**不要**跑 `--run-parser-tests`（§7.1 第 1 条）。

## 6. 新会话提示词（可直接粘贴）

```
新会话任务：SRS §13 阶段 9 —— DuMate 只读卡 + 跳回。只做这一个阶段。

先读 HANDOFF.md 全文，再读 SRS §13 的「阶段 9」、docs/adr/0011（WorkBuddy 的做法，DuMate 大概率同构）。
AGENTS.md 会自动注入，不用读。

第一步只做 9.1：只读调研 DuMate 有没有「等待」级别的可读信号。
入口先别信 HANDOFF 里那两个路径，先找它真正的 user-data-dir。
结论追加到 docs/workbuddy-dumate-investigation.md §8，每条标注 measured / documented / 无信号。

拿到结论后先停，把结论和卡片文案讲给我，等我确认再写产品代码。

红线：
  - 改 DuMate 自己的配置要先征得同意（hook 属于这类，允许但要先说）；调研本身只读
  - 不要 kill 任何进程，除非 ps -o pid,ppid,lstart 核对过归属（§7.1 第 18 条）
  - 不新建 .swift 文件；不动 NotchWindow.swift；不引第三方依赖；不引入 XCTest
  - app 正在跑时不要跑 --run-parser-tests
  - xcodebuild 重定向到文件再 grep BUILD SUCCEEDED
  - 合成点击与 AX 都碰不到刘海面板，交互验收只能靠人
  - 可以自己提交，但绝不 push、不打 tag、不 merge
  - 一步一确认：先复述任务与假设，列出要改的文件，等我明确确认再动手
```
