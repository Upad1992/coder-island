# 交接说明（截至 2026-10-25 夜；Warp / Ghostty 跳回已关闭，DuMate 图标改「D」待肉眼验收）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 24 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch`；`stable` 已包含本轮全部文档提交（合并提交，**未打新 tag**，最近一个仍是 `v0.9-icons`）。未 push
- `SRS.md §13` 阶段 0–9 全部 ✅，剩下的活不在那张表里，看本文件 §3
- **本轮（2026-10-25 夜）**：文档部分 = Warp / Ghostty 跳回关闭；代码部分 = DuMate 精灵由「H」改「D」
  （`BUILD SUCCEEDED`，已 `ditto` 装进 `/Applications` 并重启；ardot 稿也已同步；**仍待肉眼验收**）
- 安装/测试顺序（真要重装时）：`ditto` 装 → 退 app → 跑 `--run-parser-tests` → 核对归属后停测试实例
  → 删 socket → `open -a`（§7.1 第 1、23 条）

## 2. 本轮结论：Warp / Ghostty 跳回不投入

| 事实 | 证据（measured） |
|---|---|
| 这台机器上没有 Warp / Ghostty | `/Applications` 只有 `iTerm.app`；`mdfind` 空；Caskroom 空；在跑的只有 `iTerm2` |
| 用户只用 iTerm2，Terminal.app 上不跑 agent | 用户 2026-10-25 明确 |
| 那两段代码是上游继承的 | `75d6d5a`（2026-04-03，作者 `luo`），本机不可达 |
| iTerm2 走 AppleScript 读 `tty`，精确 | `AgentStatus.swift:1175-1204`，2026-10-22 实测可用 |

**决定与后续拓展全部写进 `docs/adr/0013-skip-warp-ghostty-jump.md`**：为什么不投入、代码为什么保留不删、
留下的两处地雷（Ghostty 的未验证 Cmd+N 兜底、Warp 的标签闪现），以及将来装了 Warp / Ghostty 时的取证触发条件。
**不要再重开这条调研** —— 没有安装就没有可取证的对象。

顺带修正了一条错的旧记录：`docs/known-gaps.md` 里曾写「Terminal 走 AppleScript」，代码里不是，已改。

## 3. 待办

| 序 | 任务 | 位置 | 状态 |
|---|---|---|---|
| 0 | DuMate 精灵改「D」后肉眼验收 | `AgentRowView.swift` 的 `AgentGlyph.duMate` | **待装 app + 用户看一眼**；不行就调矩阵 |
| 1 | push、打新 tag | —— | **只有用户能做** |
| 2 | 7.3 auto mode 真机测 | `docs/known-gaps.md §Claude Code` | 等用户遇到时 |
| 3 | CodeArts 卡量过大 | `docs/codearts-investigation.md §11` | 有意不修（改用户配置需逐条同意） |
| 4 | Warp / Ghostty / Terminal 跳回 | `docs/adr/0013` | 已关闭；触发条件写在 ADR 里 |
| 5 | iTerm2 跳回失败时界面无提示 | `AgentStatus.swift:1207-1212` | 未遇到就不修 |

## 4. 新会话提示词（可直接粘贴）

```
这轮没有排定的任务，先问我要做什么。

如果话题涉及「跳回」：先读 docs/adr/0013-skip-warp-ghostty-jump.md。
Warp / Ghostty 本机没装，那边的调研已经关闭，不要重开；iTerm2 那条是精确路径，别动。
AGENTS.md 会自动注入，不用读。
```
