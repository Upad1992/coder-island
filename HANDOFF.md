# 交接说明（截至 2026-11-20 上午；Qoder 通知链路已实测通过，权限卡待手动模式实测）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 1 条」）。需求见 `SRS.md`，
术语见 `GLOSSARY.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- **work tree `~/Workspace/IndependentProject/coder-island-qoder`，分支 `feat/qoder-notifications`**
  （基于 stable @ b1b7d85）。提交：`e895adc`（代码）→ `e9063cc`（ADR+HANDOFF）→ 本轮 docs 修正。
- **已安装进 /Applications 并实测通过**（08:42 起，替换了并行会话 08:34 装的 zcode 构建——
  那边要继续测 CodeArts 得重装它的；zcode 的 hook 注册在 `~/.zcode/cli/config.json`，未受影响）。
- **实测结果（2026-11-20 08:47–08:48，measured）**：Qoder GUI 会话执行用户 hooks——
  `UserPromptSubmit → PreToolUse/PostToolUse → Stop` 两轮完整周期，行 + 完成音正常（用户确认）。
  权限请求未触发（`permissionMode:"auto"` 静默放行），权限卡路径已装未测（known-gaps）。
- ADR 0014 已修正一处错误调研结论：**GUI 真实对话会写 projects 转录**（昨晚的判据用了一个
  没跑过对话的预热会话）；hook 仍是正选，轮询降级为备选。

## 2. 下一步

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 1 | 权限卡实测：Qoder 审批模式切手动 → 跑一个会问的命令 → 看权限卡 + `hook-ingress.log` 的 `PermissionRequest` 行 | known-gaps §Qoder | 卡路径与 Claude 共用分支，风险低；approve 能力是否升级（`.qoder` 开 `.approve`）等这次实测 |
| 2 | 跳转点验：点 Qoder 行跳回 app（与 Trae 同款 `app.activate`） | —— | 顺手点一下即可 |
| 3 | 用户验收后合 `stable` + 打 tag（如 `v0.11-qoder`） | —— | **只有用户能做**；本分支不 push/tag/merge |

## 3. 新会话提示词（可直接粘贴）

```
继续 Qoder 接入收尾：先读 docs/adr/0014-qoder-hook-channel.md 的「修正」「实测」两节和
HANDOFF.md §2。work tree 在 ~/Workspace/IndependentProject/coder-island-qoder
（分支 feat/qoder-notifications），不要在主 checkout 动手。
AGENTS.md 会自动注入，不用读。
```
