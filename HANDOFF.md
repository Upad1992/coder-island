# 交接说明（截至 2026-11-20 上午；Qoder 通知已合入 stable，待用户验收 + 打 tag）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 自动注入，不用再读；
需求见 `SRS.md`，术语见 `GLOSSARY.md`，卡片动作对照 `docs/card-actions.md`，决策
`docs/adr/`（CodeArts 卡量治理 = 0014，ZCode 接入 = 0015，Qoder 接入 = 0016），
已知缺口 `docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- 本提交 = **`feat/qoder-notifications` 合入 `stable`**（Qoder CN 通知接入，hook 通道，
  实测通过；ADR 0016）。合并前 stable 已含 CodeArts 三项修复 + ZCode 全套（v0.12-zcode），
  冲突均为 zcode/qoder 加性并排，双侧保留。
- worktree 布局：主 checkout（`coder-island/`）在 `stable`（本合并在此完成）；
  `coder-island-zcode` 在 `feat/zcode-notify`；`coder-island-qoder` 在
  `feat/qoder-notifications`（开发分支，4 个提交：`e895adc`→`e9063cc`→`228451d`→`cb3d2a3`）。
- **合并后尚未重新构建安装**：`/Applications/Coder Island.app` 目前是 v0.12-zcode 时代的
  构建（不含 Qoder），需要按 BUILD.md 重装后才有 Qoder 通知。
- Qoder 实测结论（2026-11-20 08:47–08:48，measured）：GUI 会话执行用户 hooks，
  `UserPromptSubmit → PreToolUse/PostToolUse → Stop` 两轮完整周期，行 + 完成音正常
  （用户确认）。权限卡路径已装未实测（`permissionMode:"auto"` 静默放行，known-gaps §Qoder）。
- ADR 0016 已修正一处调研结论：GUI 真实对话会写 projects 转录；hook 仍是正选，
  轮询降级为备选。

## 2. 下一步

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 1 | 构建合并后版本并安装（BUILD.md），日常观察 ZCode/CodeArts/Qoder 三家共存 | —— | 本合并的验收动作 |
| 2 | Qoder 权限卡实测：审批模式切手动 → 跑一个会问的命令 → 看权限卡 + `hook-ingress.log` 的 `PermissionRequest` 行 | known-gaps §Qoder | 卡路径与 Claude 共用分支，风险低；`.qoder` 是否开 `.approve` 等这次实测 |
| 3 | Qoder 跳转点验：点 Qoder 行跳回 app（与 Trae 同款 `app.activate`） | —— | 顺手点一下即可 |
| 4 | 用户验收后打 tag（如 `v0.13-qoder`）+ push | —— | **只有用户能做** |
| 5 | CodeArts：ed_write 卡形态补测（可选）、socket 死线率观察（§9.2） | `docs/codearts-card-volume.md` | 承接上轮待办 |

## 3. 新会话提示词（可直接粘贴）

```
Qoder 通知（ADR 0016）已合入 stable（本合并提交），但 /Applications 里还是旧构建。
先按 BUILD.md 构建安装，再做 HANDOFF.md §2 的实测清单（权限卡、跳回）。
Qoder 出问题从 hook-ingress.log 和 hook-payloads.log（/permission-qoder、/event-qoder 段）查起。
AGENTS.md 自动注入。跳回话题先读 docs/adr/0013；Warp / Ghostty 已关闭，不要重开。
```
