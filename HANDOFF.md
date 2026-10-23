# 交接说明（截至 2026-10-23 下午；阶段 9 与图标集已收官，下一步 = Warp / Ghostty 跳回）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 24 条」）。需求见 `SRS.md`，
术语见 `CONTEXT.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 分支 `feat/multi-agent-notch` 与 `stable` 已合并，合并点 tag **`v0.9-icons`**
  （上一版 `v0.8-dumate`）。未 push（推是用户的事）
- `BUILD SUCCEEDED`；已安装 app = 本轮 `bd3181d` 的 Debug 构建（`ditto` 原地覆盖，
  运行中的 pid 见 `ps -o pid,lstart,command -ax | rg "Coder Island"`）
- 工作区干净。`.claude/settings.local.json` 与 `scripts/probe-codearts.sh` 已纳入版本控制
- `SRS.md §13` 阶段 0–9 全部 ✅，剩下的活不在那张表里，看本文件 §3 和 `docs/known-gaps.md`
- 安装/测试顺序：**`ditto` 装 → 退 app → 跑 `--run-parser-tests` → 核对归属后停测试实例
  → 删 socket → `open -a`**（§7.1 第 1、23 条）

## 2. 这一轮解决了什么（2026-10-23 下午）

| 项 | 提交 | 证据 |
|---|---|---|
| 五个 agent 专属 7×7 精灵 | `bd3181d` | `AgentGlyph` + `GlyphPixelChar`；28 处 TODO 清零；`BUILD SUCCEEDED` |
| 图标文档与死路记录 | `36f3fd4` | `docs/icon-design-brief.md §2–§3` |
| 旧 CodeBuddy 精灵留档 | `339afd6` | brief §7 + `docs/images/spare-sprite-classic-codebuddy.png` |
| 图标集决策 | `c68f9c3` | `docs/adr/0012-agent-icon-set.md` |
| 配置与脚本纳管 | `afd38fb` `c98936f` | 工作区不再有 `??` |

关键事实（别重复挖）：

1. **屏幕验收没做过**：五个精灵在 16pt / 13pt 的实际观感只有人眼能看（合成点击与 AX
   都碰不到刘海面板，§7.1 第 21 条）。重点看 dumate 的「H」会不会糊、workbuddy 的琥珀够不够亮
2. **7.3 auto mode 那行仍未真机验证**：测法已写进 `docs/known-gaps.md §Claude Code`，
   判据是「后续调用不再出卡」，不是「当次调用放行」
3. ardot 稿：`Page 1` → frame `Agent Icons · 7×7`，只剩 A 组（外部平台那组已删）

## 3. 下一步：Warp / Ghostty 跳回（下一轮的主任务）

**问题**：点通知想跳到产生它的那个终端标签页。iTerm2 与 Terminal.app 走 AppleScript，
已实测可用；**Warp 和 Ghostty 没有可用脚本接口**，现在是"曲线"定位，实际退化。

**现在的实现**（`CoderIsland/Agents/AgentStatus.swift`）：

- 分派在 `:298-316`：Warp / Ghostty 各走 `writeXxxTabTitleIfPossible()` → `jumpToXxxTab()`
- 手法：`app.activate` → 往 tty 写 OSC 转义把窗口标题改成唯一标记 → `usleep(100ms)`
  → 用辅助功能 API 枚举 tab 按钮、按标题找标记 → 点它
- **卡点**：正在跑的 TUI（Codex / Claude 全屏界面）持续重绘、自己写标题，标记在 AX 读到前
  就被覆盖 → 匹配失败 → 只剩「把 app 拉到前台」

**下一轮先做调研，不要先写代码。** 三个方向按顺序试：

1. **Warp**：读它自己的数据（sqlite / 会话记录），找「tab ↔ tty」映射，绕开标题
2. **Ghostty**：有没有 IPC / 配置层面的接口能问到 tab 列表
3. 都走不通 → 接受降级，但把 UI 说清楚（「已激活 Warp，未定位标签」），别让人当 bug 报

**前提**：Warp / Ghostty 需要辅助功能权限，只能人手动授权（§7.1 第 4 条）。

## 4. 待办清单

| 序 | 任务 | 位置 | 状态 |
|---|---|---|---|
| 1 | Warp / Ghostty 跳回 | `AgentStatus.swift` | **下一轮主任务** |
| 2 | 肉眼验收五个新图标 | 刘海面板 16pt / 13pt | 待用户 |
| 3 | 7.3 auto mode 真机测 | 见 `docs/known-gaps.md` | 待用户遇到时 |
| 4 | CodeArts 卡量过大 | `docs/codearts-investigation.md §11` | 有意不修（要改用户配置，需逐条同意） |
| 5 | push、打新 tag | —— | **只有用户能做** |

## 5. 新会话提示词（可直接粘贴）

```
新会话任务：处理 Warp / Ghostty 的「跳回」—— 点通知要落到产生它的那个终端标签页。

先读 HANDOFF.md 全文，尤其 §3（已试过的手法、卡在哪、要试的三个方向）。
AGENTS.md 会自动注入，不用读。

这一轮是调研优先：三条路（Warp 读它自己的数据 / Ghostty 的 IPC / 接受降级但改 UI 文案）
先各自评估可行性，把证据摆出来再决定写不写代码。不要一上来就改 AgentStatus.swift。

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
