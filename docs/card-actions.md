# 卡片动作说明

本文件只定义「卡片上每一个可点的东西，到底向 agent 发了什么」。术语见 `GLOSSARY.md`，
撤卡判据见 `docs/adr/0006-retire-cards-on-causal-evidence-only.md`。本文件不含示例。

## 1. 两种卡

**权限卡（Permission Card）**：请求的内容是「这一次工具调用能不能执行」。

**提问卡（Question Card）**：请求的内容是「请你回答一个问题」，答案是选项或自由文本。

两者都是待决请求，都占一条 hook 连接，都以答复或作废结束。

## 2. 动作对照表

| 动作 | 出现在 | 向 agent 发出 | agent 侧结果 | 我们这侧 |
|---|---|---|---|---|
| `Yes` | 权限卡 | `allow` | 该次调用执行 | 撤卡 |
| `Yes, and don't ask again` | 权限卡 | `allow` + `updatedPermissions` | 执行，并写入一条允许规则 | 撤卡 |
| `Yes, and let auto mode review the rest` | 权限卡（仅 Claude） | `allow` + `updatedPermissions[{type:"setMode", mode:"auto", destination:"session"}]` | 执行，且这个会话之后的调用交给 auto mode 的分类器 | 撤卡 |
| `No` | 权限卡 | `deny` + 拒绝原因 | 该次调用不执行 | 撤卡 |
| 选项 | 提问卡 | 选项文本 | 作为该问题的答案返回 | 撤卡 |
| 勾选后提交 | 提问卡（多选） | 所选标签以 `", "` 连接 | 同上 | 撤卡 |
| 自定义输入框回车 | 提问卡 | 输入文本 | 同上 | 撤卡 |
| 自定义输入框留空回车 | 提问卡 | 与提问卡的 `×` 相同 | 见 §3 | 撤卡 |
| `×` | 权限卡 | `{}`（无决定） | 见 §3 | 撤卡 |
| `×` | 提问卡 | `deny` + 取消说明 | 提问被取消，agent 继续 | 撤卡 |

除上表外，请求还会因 TTL 到期、对端进程消失、对应工具调用已完成而作废；这三条都不经过任何按钮。

CodeArts 的提问卡是表外的例外：它的答复不走 hook 返回，而是由插件在本进程里 POST
（`docs/adr/0019`）。所以「向 agent 发出」那一列对它成立的是同一句话的另一种写法——
选项文本变成 `answers` 数组的一个元素，`×` 则什么都不发。

## 3. `×` 的准确含义

规则只有一条：**`×` 是「关掉这张卡」，不是「拒绝」。拒绝由 `No` 承担。**

但两类卡要达到「关掉」这个效果，发出的东西不同，原因是 CLI 语义：

- 「无决定」对权限请求有效——agent 可以继续走它自己的对话框。
- 「无决定」对 Claude 的提问无效——agent 会继续等，所以提问卡的 `×` 必须发一个显式的拒绝才能终止。
- 「无决定」对 CodeArts 的提问**有效且必须如此**：它的问题不是 hook 调用，我们不发 POST 就等于没答，
  TUI 那份提示仍然亮着。给它发 reject 等于替用户答了一个他没给的答案（AGENTS §6.4）。

因此提问卡的 `×` 产生的是一个决定，按词表属于**答复**；权限卡的 `×` 不产生决定，属于**作废**；
CodeArts 提问卡的 `×` 与权限卡一样属于**作废**。

## 4. `×` 在不同平台上的实际后果

同一个权限卡 `×`，因为两个 CLI 的对话框时序不同，后果也不同：

| 平台 | 权限请求的对话框时序 | 权限卡 `×` 的实际后果 |
|---|---|---|
| Claude Code | 与我们的卡**同时**存在 | 只撤掉我们这份副本；agent 侧什么都不变 |
| CodeBuddy | hook 先返回，之后才弹 | 问题转移到 CodeBuddy 自己的对话框 |

## 5. 平台 × 卡片类型

| 平台 | 权限卡 | 提问卡 |
|---|---|---|
| Claude Code | 有 | 有（可作答） |
| CodeBuddy | 有 | 有，但**只读**：能看问题与选项、点击跳回终端，不能作答 |
| CodeArts | 有 | **一问可作答**（答复由插件 POST 回内核，`docs/adr/0019`）；多问题的一整轮提问仍是只读 + 跳回，因为卡片一次只收一个答案 |
| Codex | 无 | 无（hooks 未启用，状态来自会话扫描） |
| Trae CN | 无 | 无（无 hook，只有轮询「一轮结束」） |
| DuMate | 无 | 有，但**只读**：问题与 header 来自 opencode 的 SQLite，点击激活 app；授权请求不在库里，看不到 |

## 6. 已知不一致

1. 同一个 `×` 图标在两类卡上语义不同：权限卡是「撤回」，提问卡是「拒绝」。这是 CLI 语义决定的，不是实现疏漏。
2. Claude Code 上权限卡的 `×` 没有信息价值——终端里那份对话框本来就一直在；该卡片的 tooltip（"Dismiss here and answer in the terminal instead"）与实际不符。
3. Claude Code 上用户在自己的对话框里答完之后，我们无法把那次工具调用关联回卡片，卡片会滞留到 TTL。原因是它的 `PermissionRequest` 不带 `tool_use_id`。
4. CodeBuddy 的提问不走 `PermissionRequest`，只靠 `Notification`（`notification_type=permission_prompt`）发现，因此没有回传通道；卡片只读，撤卡靠 `PostToolUse(AskUserQuestion)` 或 TTL。
5. CodeArts 的提问答复不占用 hook 返回值：`question-ca` 那条连接只负责把用户点的选项带回插件，真正写进内核的是插件那次 POST（`docs/adr/0019`）。因此"连接已经断了、卡片还亮着"会让一次点击落空——等待上限取 330s、刻意大于卡片 TTL 的可配上限 300s，就是为了让它不发生。

第 2、3 条属于交互问题，处理时机见 `SRS.md` 阶段 6。
