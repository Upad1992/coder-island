# 交接说明（截至 2026-10-23 中午，阶段 9 收官；下一项待用户指定）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 24 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`，`HEAD` = `93d13e1`；**比 `stable` 多 4 个提交**
  （3 篇文档 + DuMate 接入），未 push、未打 tag —— 合入与打 tag 是用户的事
- 上一枚 tag 仍是 `v0.7-workbuddy`（= 当前 `stable`）
- 回归 **60/60**（2026-10-23 10:49，含 3 条新 DuMate 断言）；`BUILD SUCCEEDED`
- 已安装 app = 当前 HEAD 的 Debug 构建（`ditto` 原地覆盖，二进制 10:47）；
  运行中的实例用 `pgrep -x "Coder Island"` 查
- 工作区残留：`.claude/settings.local.json`（工具自动写，别提交）、
  `scripts/probe-codearts.sh`（刻意未跟踪）
- 学习到的顺序没变：**先 `ditto` 装 → 退 app → 跑 `--run-parser-tests` → 核对归属后停测试实例
  → 删 socket → `open -a`**。那只测试实例不会自己退（§7.1 第 23 条）

## 2. 这一轮解决了什么

阶段 9（DuMate 只读卡）全部落地并通过真机验收，证据链完整：

| 环节 | 证据 |
|---|---|
| 调研 | `docs/workbuddy-dumate-investigation.md` §8（§8.7 = 等待期的活体验证） |
| 决策 | 沿用 `docs/adr/0011`（同形态：轮询 + 只读卡），**没有新开 ADR** |
| 状态跳变 | `status-trace.log`：`running → waiting(副行=通知测试) → running → justFinished` + `completion_sound`（2026-10-23T02:52:38–02:52:55Z） |
| 行生命周期 | `lifecycle.log`：`row-add agent=dumate id=dumate-ses_gffe5e99…` |
| 回归 | `parser-tests.log` 末行 `Parser tests: 60/60 passed` |

关键事实（细节在 §8，别重复挖）：

1. 真库 = `~/Library/Application Support/qianfan-desktop-app/qianfan_desk_xdg/<userId>/data/opencode/opencode.db`
   （`…/qianfan-desktop-app/` 只是 Electron 的 `--user-data-dir`）
2. DuMate 内嵌 **opencode 分叉**（`dumate-opencode serve :52986`）+ Go 后端（`:52547`）+ router
3. 「在等你」= `part.tool='question'` 且 `state.status='running'`，**提问当刻已落盘**（44 秒的等待期内实测）
4. 「一轮结束」= assistant `message.data.time.completed` 出现；`status` part 只是 UI 进度标记
5. **「等你授权」无信号**：`permission` 表是规则不是队列；HTTP `:52986` 需 inappkey（403）
6. `userId` 会变（`4a5cbff…` → `697dd…`），路径必须 glob 取 mtime 最新，不能写死

顺带产出：`docs/subagent-runaway-analysis.md` + `AGENTS.md §7.1` 第 24 条（subagent 空跑的根因与派发纪律）。

## 3. 接下来的任务

| 候选 | 位置 | 状态 |
|---|---|---|
| 阶段 6 视觉（6.3 / 6.4 / 6.5） | `SRS.md §13` | 一直押后：等用户用一段时间、指出具体交互问题再动 |
| 7.3 / 7.4 | `SRS.md §13` | 未排期 |
| 合并 `stable` + 打 tag | —— | **只有用户能做的动作** |

## 4. 已核事实与参考落点

| 项 | 值 | 证据 |
|---|---|---|
| DuMate | `com.baidu.qianfan.desktop`，1.0.87，Electron 43.1.1 | 实测 |
| DuMate 数据 | `qianfan_desk_xdg/<userId>/data/opencode/{opencode.db,memory.db}`，旧 id 库 153 MB | 实测 |
| 扫描入口 | `AgentManager.scanDuMateSessions()` + `parseDuMateSnapshot(...)`（纯函数，有测试） | 代码 |
| 图标落点 | `rg "TODO\(dumate\)"` 找 7 处，百度蓝 `(0.29,0.51,0.96)` | 代码 |
| WorkBuddy | 同形参照：`scanWorkBuddySessions()`，`docs/adr/0011` | 代码 + ADR |

## 5. 日志速查

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/lifecycle.log` | `launch` / `sweep-*` / `conn-*` / `row-add` / `row-remove reason=…`；`dumate-scan` 只在查询失败时出现 |
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 action 一行 |
| `~/Library/Logs/CoderIsland/status-trace.log` | `session_appeared` / `status_changed` / `completion_sound`，按 `agent=…` 过滤 |
| `~/Library/Logs/CoderIsland/parser-tests.log` | 回归结果，最后一行是 `Parser tests: N/N passed` |

时间戳是 **UTC**。app 在跑时**不要**跑 `--run-parser-tests`（§7.1 第 1 条）。

## 6. 新会话提示词（可直接粘贴）

```
新会话任务：<按 SRS §13 指定阶段>。只做这一个阶段。

先读 HANDOFF.md 全文，再读 SRS §13 对应阶段、相关 docs/adr。AGENTS.md 会自动注入，不用读。

第一步只做调研类任务（xxx.1）：结论追加到已有调研文档的对应小节，每条标注
实测 / 文档 / 无信号；拿到结论后先停，把结论和卡片文案讲给我，等我确认再写产品代码。

红线：
  - 改别的工具自己的配置要先征得同意（先说清改哪个文件、哪个键）
  - 不要 kill 任何进程，除非 ps -o pid,ppid,lstart 核对过归属（§7.1 第 18 条）
  - 不新建 .swift 文件；不动 NotchWindow.swift；不引第三方依赖；不引入 XCTest
  - app 正在跑时不要跑 --run-parser-tests
  - xcodebuild 重定向到文件再 grep BUILD SUCCEEDED
  - 合成点击与 AX 都碰不到刘海面板，交互验收只能靠人
  - 可以自己提交，但绝不 push、不打 tag、不 merge
  - 一步一确认：先复述任务与假设，列出要改的文件，等我明确确认再动手
```
