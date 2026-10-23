# 交接说明（截至 2026-10-23 中午，阶段 6.2 / 7.3 已完成；当前进行中 = 图标重画）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 24 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`，`HEAD` 见 `git log -1`（本文件自身也是提交，所以提交数会变——
  用 `git rev-list --count stable..HEAD` 查）；未 push、未合入、未打 tag（合入与 tag 是用户的事）
- `stable` = `b6288b1` = tag **`v0.8-dumate`**（阶段 9 收官点）
- 回归 **61/61**；`BUILD SUCCEEDED`；已安装 app = `bc040db` 的 Debug 构建（`ditto` 原地覆盖）
- 工作区残留：`.claude/settings.local.json`（工具自动写，别提交）、
  `scripts/probe-codearts.sh`（刻意未跟踪）
- 安装/测试顺序没变：**`ditto` 装 → 退 app → 跑 `--run-parser-tests` → 核对归属后停测试实例
  → 删 socket → `open -a`**（§7.1 第 1、23 条）

## 2. 这一轮解决了什么

| 项 | 提交 | 证据 |
|---|---|---|
| 阶段 9 DuMate（上一轮） | `b6288b1` | `status-trace.log`：`running → waiting(副行=通知测试) → justFinished`；`docs/workbuddy-dumate-investigation.md §8` |
| 阶段 6.2 视觉 | `a742b76` | 卡片改纯黑实底 + 底部色晕 + 胶囊按钮；裁定写进 `docs/design-spec.md §0` |
| 阶段 7.3 auto mode | `bc040db` | 权限卡第三行，回包 `updatedPermissions[{setMode, auto, session}]`，有断言；**未真机点过** |
| SRS 状态更正 | `bfdf72a` | 6.1/6.3/6.4/6.5/7.4 其实早已做完，SRS 一直没标 |

关键事实（细节在文档，别重复挖）：

1. DuMate 真库 = `…/qianfan_desk_xdg/<userId>/data/opencode/opencode.db`；`userId` 会变，必须 glob 取最新
2. 它的「在等你」= `part.tool='question'` 且 `state.status='running'`，**提问当刻即落盘**
3. 「等你授权」不可见（`permission` 表是规则不是队列）
4. 卡片 5 项视觉参数 = 圆角 20 / 实底 `#141518` / 描边 `white .035` / 底部色晕按状态取色 / 按钮胶囊 12.5 medium

## 3. 当前进行中：图标重画（**没进代码**）

用户提供了 Trae / WorkBuddy / DuMate / CodeBuddy 四张品牌图，要求把 7×7 像素精灵按它们重画。
已在 ardot 里出了第一版，**用户认为还不够好**，要继续改。

- **约束、当前五套矩阵、我自己看出的 5 个不足、交付格式、ardot 两个坑**：
  全部在 `docs/icon-design-brief.md`。改设计前先读它，不要重新推导约束。
- ardot 里的稿子在「最近连接的那个文件」的 `Page 1`，frame `Agent Icons · 7×7`；
  新会话先 `fetch_editor_state` 确认连的是哪个文件（连接换过，旧稿不在当前连接上）
- 设计定稿后的落点：每个角色一个 `struct` 放进 `AgentRowView.swift`（不新建 .swift），
  走同一个 `PixelCharEngine`，替换 21 处 `TODO(trae|codearts|dumate)`

## 4. 接下来的任务（按建议顺序）

| 序 | 任务 | 位置 | 状态 |
|---|---|---|---|
| 1 | 继续改图标（5 个不足见 brief §3） | `docs/icon-design-brief.md` | 进行中 |
| 2 | 图标定稿后写进代码 | `AgentRowView.swift` + 21 处占位 | 未开始 |
| 3 | CodeArts 卡量过大 | `docs/codearts-investigation.md §11` | 有意不修（不改用户配置） |
| 4 | Warp / Ghostty 跳回 | `docs/known-gaps.md` | 卡在 OSC 标题被 TUI 覆盖 |
| 5 | 合并 `stable` + 打 tag | —— | **只有用户能做** |

## 5. 已核事实与参考落点

| 项 | 值 |
|---|---|
| DuMate | `com.baidu.qianfan.desktop` 1.0.87，Electron 43.1.1，内嵌 opencode 分叉 |
| 扫描入口 | `AgentManager.scanDuMateSessions()` + `parseDuMateSnapshot(...)`（纯函数，有测试） |
| 像素引擎 | `PixelCharEngine`（`AgentRowView.swift`）：pitch 2pt / 方块 1.7pt / 单色 / 两层辉光 |
| 图标占位 | `rg "TODO\((trae|codearts|dumate)\)"` → 21 处；CodeBuddy 的精灵已在用，换它会立刻影响现有序 |
| 卡片底色 | `NotchView.swift` 的 `cardGlow` / `cardFill`（阶段 6.2 落的） |

## 6. 日志速查

| 日志 | 内容 |
|---|---|
| `~/Library/Logs/CoderIsland/lifecycle.log` | `launch` / `sweep-*` / `conn-*` / `row-add`；`dumate-scan` 只在查询失败时出现 |
| `~/Library/Logs/CoderIsland/status-trace.log` | `session_appeared` / `status_changed` / `completion_sound`，按 `agent=…` 过滤 |
| `~/Library/Logs/CoderIsland/parser-tests.log` | 末行 `Parser tests: N/N passed` |
| `~/Library/Logs/CoderIsland/hook-ingress.log` | 每条 action 一行 |

时间戳是 **UTC**。app 在跑时**不要**跑 `--run-parser-tests`。

## 7. 新会话提示词（可直接粘贴）

```
新会话任务：继续当前任务（图标重画），然后按 HANDOFF §4 的顺序往下走。

先读 HANDOFF.md 全文，再读 docs/icon-design-brief.md（约束、当前矩阵、5 个待改不足都在里面）。
AGENTS.md 会自动注入，不用读。

图标这条线：不要重新推导约束，直接在 ardot 的现有稿上改。
ardot 侧两个坑（U(svg) 不生效、必须逐格画）也记在 brief §5，先看一眼再动手。
改完把矩阵贴给我确认，定稿后我再说要不要进代码。

红线：
  - 改别的工具自己的配置要先征得同意（先说清改哪个文件、哪个键）
  - 不要 kill 任何进程，除非 ps -o pid,ppid,lstart 核对过归属（§7.1 第 18 条）
  - 不新建 .swift 文件；不动 NotchWindow 的窗口类；不引第三方依赖；不引入 XCTest
  - app 正在跑时不要跑 --run-parser-tests
  - xcodebuild 重定向到文件再 grep BUILD SUCCEEDED
  - 合成点击与 AX 都碰不到刘海面板，交互验收只能靠人
  - 可以自己提交，但绝不 push、不打 tag、不 merge
  - 一步一确认：先复述任务与假设，列出要改的文件，等我明确确认再动手
```
