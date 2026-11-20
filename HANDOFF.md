# 交接说明（截至 2026-11-20；ZCode 通知 e2e 通过并合入 stable，CodeArts 双修复同支，tag v0.12-zcode）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 自动注入，不用再读；
需求见 `SRS.md`，术语见 `GLOSSARY.md`，决策 `docs/adr/`（**编号更正：CodeArts 卡量治理 =
0014，ZCode 接入 = 0015**；两者曾各自占用 0014，合并时已改号）。**本文件只记录当前精确位置
和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- worktree 布局：主 checkout（`coder-island/`）在 `stable`；`coder-island-zcode` 在
  `feat/zcode-notify`（本轮 worktree，用户规则：操作限于本 worktree）；`coder-island-qoder`
  是另一会话的 `feat/qoder-notifications`，勿动。
- 本轮把 **ZCode 通知**（feat/zcode-notify）与 **CodeArts 卡量治理**（stable 上 10 个提交）
  合并：stable 并入 feat/zcode-notify 解冲突后，stable 快进到合并点，tag **`v0.12-zcode`**。
- ZCode 提交链：`5b9027d`（功能）、`8cfdafe`（ADR）、`84c27a0`（幻影行修复）、
  `aa9f6dc`（ADR 实测回填）+ 合并提交（含一条漏提交的 ParserTests 断言修正）。
- `/Applications/Coder Island.app` = 合并后构建：**同时含** CodeArts 三项修复
  （白发卡过滤、子会话 idle 按 sessionID 过滤、busy 行状态驱动）与 ZCode 全套。
  此前 zcode 构建曾覆盖掉 CodeArts 修复，本次合并重装已恢复。
- 旧 stable 备份：`~/Library/CoderIslandAppBackups/20261120-081431/`。

## 2. ZCode 验收结果（2026-11-20 晨，全 measured，ADR 0015 证据表）

| 链路 | 证据 |
|---|---|
| UserPromptSubmit / PostToolUse → 会话行 | ingress log 逐条落行 |
| PermissionRequest → 只读卡 | `PermissionRequest`+`NoticeCard` 同秒；payload snake/camel 双键、cwd、tool_use_id 实测 |
| **红线：`{}` 不放行** | 用户确认 ZCode 自弹对话框；工具 33s 后才执行；yolo 下普通 Bash 不产生 PermissionRequest |
| 答复后精确撤卡 | `Retire reason=tool-completed age=33s`（tool_use_id 匹配） |
| 点卡跳回 | 用户确认切回 ZCode |
| Stop → 完成通知 | `00:25:47 Stop`；**排队消息不结束 turn**——未结束时提交的消息无 UserPromptSubmit/Stop |
| 压缩幻影行 | 一次性 sid 的 SessionStart 曾各建一行 → 84c27a0：SessionStart 只作心跳不建行 |

## 3. CodeArts 状态（承接 stable 版交接）

- 白发卡过滤（`131f366`）、子会话 idle 过滤（`d9a1ec4`）、busy 行状态驱动（`d88ef26`）
  均在 stable；插件已部署 `~/.codeartsdoer/plugins/`；真会话验收见
  `docs/codearts-card-volume.md` §3。ADR = `docs/adr/0014`。
- ed_write 卡形态补测（可选）、socket 死线率观察（§9.2）仍在待办。

## 4. 待办

| 序 | 任务 | 位置 | 状态 |
|---|---|---|---|
| 1 | ZCode 日常观察几天：完成音不误报、卡量合理、无幻影行 | —— | 用户自然使用 |
| 2 | CodeArts 行状态双修复的观察确认 | `AgentManager.swift` session.status case | 等用户自然遇到 |
| 3 | ed_write 卡形态补测（可选） | `docs/codearts-card-volume.md` §3 | 有空再测 |
| 4 | hook socket 死线率当日偏高 | `docs/codearts-investigation.md §9.2` | 另案观察 |
| 5 | push | —— | **只有用户能做** |
| 6 | 7.3 auto mode 真机测 / Warp-Ghostty 跳回 / iTerm2 无提示 | 各 ADR | 维持原状 |

## 5. 新会话提示词（可直接粘贴）

```
ZCode 通知（ADR 0015）与 CodeArts 修复（ADR 0014）都已合入 stable（v0.12-zcode）。
ZCode 出问题从 hook-ingress.log 和 hook-payloads.log（/permission-zc 段）查起；
CodeArts 卡量看 docs/codearts-card-volume.md。先问我要做什么。
跳回话题先读 docs/adr/0013；Warp / Ghostty 已关闭，不要重开。AGENTS.md 自动注入。
```
