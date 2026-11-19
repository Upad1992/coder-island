# 交接说明（截至 2026-11-20 凌晨；Qoder CN 通知接入已编码完成，GUI 实测未做）

新会话从这里开始读。项目背景与长期规则在 `AGENTS.md` —— 它由 CodeBuddy **自动注入上下文**，
不用再读；需要时直接引用条目（如「AGENTS.md §7.1 第 1 条」）。需求见 `SRS.md`，
术语见 `GLOSSARY.md`，卡片动作对照 `docs/card-actions.md`，决策 `docs/adr/`，已知缺口
`docs/known-gaps.md`。**本文件只记录当前精确位置和下一步的落点，每轮整篇重写。**

## 1. 现在在哪

- **work tree `~/Workspace/IndependentProject/coder-island-qoder`，分支 `feat/qoder-notifications`**
  （基于 stable @ b1b7d85；主 checkout 仍停在 `stable`，本轮没动它）。
- 本轮提交：`e895adc feat(qoder): 接入 Qoder CN 通知与跳回`（代码）；文档提交见 §3。
- `BUILD SUCCEEDED`；`--run-parser-tests` **64/64 通过**（含新增 3 例 Qoder 用例）。
  测试跑完后已按 §7.1 第 1 条恢复：测试实例已停、socket 已删、生产 app 已用
  `/Applications` 里的旧版本重启（pid 会变，看 `ps`）。
- 设计与证据全部写在 **`docs/adr/0014-qoder-hook-channel.md`** —— 想动手前先读它。

## 2. 本轮做了什么

Qoder CN（阿里 GUI agent）按用户需求接入：权限请求或一轮结束时通知 + 跳回 app。
与 Trae 的本质差别：**Qoder GUI 会话什么都不落盘**（projects jsonl 只有 CLI 写、segments
只有内部 phase），轮询没有对象；但它的 hook 系统与 Claude 协议同构且 GUI/CLI 共用同一
runtime，所以走 hook 通道。会话模型是 hook 事件注册表（CodeArts 心跳注册表的加厚版），
`Stop` 事件即一轮结束并播完成音；跳转零代码（`terminalApp = "Qoder CN"` 命中通用
`app.activate` 分支）；能力上限 notify + jump（approve 理论可行但未实测，先不开）。

## 3. 下一步（按顺序）

| 序 | 任务 | 位置 | 说明 |
|---|---|---|---|
| 1 | **GUI 实测**：装新 build → 开 `askHooksEnabled`（会写 `~/.qoder-cn/settings.json`）→ 用户跑一次真实 Qoder GUI 会话 → 看 `~/Library/Logs/CoderIsland/hook-ingress.log` 是否出现 `event-qoder` / `PermissionRequest` | ADR 0014 结论 5 | **唯一悬而未决的推断**。装 build 前记得 `ditto` 到位（§7.1 第 10 条）；写 `~/.qoder-cn/settings.json` 前先 `cp` 备份（§9），并把备份路径报给用户 |
| 2 | 实测通过 → 考虑升 `.approve`（`PermissionRequest` 回 decision 协议上支持） | `AgentStatus.swift` 能力矩阵 | 须先测 GUI 回写 |
| 3 | 实测通过 + 用户验收 → 合 `stable` + 打 tag（如 `v0.11-qoder`） | —— | **只有用户能做**；本分支不许 push/tag/merge |
| 4 | 若 GUI 不触发用户 hooks：退回轮询方案重新调研，或关掉这条线 | ADR 0014 重估触发条件 | 不要在未实测前改设计 |

## 4. 新会话提示词（可直接粘贴）

```
继续 Qoder 接入的实测：先读 docs/adr/0014-qoder-hook-channel.md 和 HANDOFF.md §3。
work tree 在 ~/Workspace/IndependentProject/coder-island-qoder（分支 feat/qoder-notifications），
不要在主 checkout 动手。实测前按 §9 备份 ~/.qoder-cn/settings.json 并征得同意。
AGENTS.md 会自动注入，不用读。
```
